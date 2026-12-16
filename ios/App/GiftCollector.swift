import UIKit
import ARKit
import Vision
import CoreImage
import ImageIO

struct HuntPhoto: Codable {
    var id = UUID()
    let owner: String
    let width: Float
    let jpeg: Data
    let kind: String // front, side, flat, or figure
    func imageAnchor() -> ARReferenceImage? {
        guard kind != "figure", let cg = UIImage(data: jpeg)?.cgImage else { return nil }
        let image = ARReferenceImage(cg, orientation: .up, physicalWidth: CGFloat(width))
        image.name = id.uuidString
        return image
    }
}
struct HuntSetup: Codable {
    var photos: [HuntPhoto] = []
    var rimEnabled: Bool?
    var cart = SIMD3<Float>(0.35, 0.22, 0.25) // inside width, height, depth
}
struct CapturePlan {
    let owner: String
    let width: Float
    let kind: String
}
enum GiftStage: String, Codable { case hidden, carried, delivered }
struct GiftPose {
    let position: SIMD3<Float>
    let time: TimeInterval
    var movement:Float? = nil
}
struct CartPose {
    let center: SIMD3<Float>
    let normal: SIMD3<Float>
    let side: SIMD3<Float>
    let size: SIMD3<Float>
    init?(_ anchor: ARImageAnchor, kind: String, dimensions: SIMD3<Float>) {
        let t = anchor.transform
        // Photos are centered on an upright exterior wall, facing outward.
        let n = SIMD3(t.columns.1.x, 0, t.columns.1.z)
        guard simd_length(n) > 0.85 else { return nil }
        normal = simd_normalize(n)
        side = simd_cross(SIMD3(0,1,0), normal)
        size = kind == "side" ? SIMD3(dimensions.z, dimensions.y, dimensions.x) : dimensions
        center = SIMD3(t.columns.3.x,t.columns.3.y,t.columns.3.z) - normal * size.z / 2
    }
    init(center:SIMD3<Float>,axis:SIMD3<Float>,dimensions:SIMD3<Float>){
        self.center=center
        normal=simd_normalize(SIMD3(axis.x,0,axis.z));side=simd_cross(SIMD3(0,1,0),normal)
        size=dimensions
    }
    func local(_ world: SIMD3<Float>) -> SIMD3<Float> {
        let d = world - center
        return SIMD3(simd_dot(d,side), d.y, simd_dot(d,normal))
    }
}
final class GiftCollector {
    private var floorSpots:[String:SIMD3<Float>] = [:]
    private var resting:[UUID:GiftPose] = [:]
    func spot(_ id:UUID)->SIMD3<Float>? {floorSpots[id.uuidString]}
    private func persistSpots(){
        if let data=try? JSONEncoder().encode(floorSpots){UserDefaults.standard.set(data,forKey:"hunt.floor-spots")}
    }
    func updateSpot(_ id:UUID,_ pose:GiftPose?,floor:Float?,height:Float){
        let key=id.uuidString
        if let pose=pose,let old=floorSpots[key],simd_distance(old,pose.position)>0.11 {
            floorSpots[key]=nil;persistSpots()
        }
        guard stage(id) == .carried, let pose=pose, let floor=floor,
              abs(pose.position.y-floor) <= max(0.08,height+0.03) else {resting[id]=nil;return}
        if let start=resting[id],simd_distance(start.position,pose.position)<0.035 {
            if pose.time-start.time>0.8 && floorSpots[key]==nil {floorSpots[key]=pose.position;persistSpots()}
        } else{resting[id]=pose}
    }
    private let key = "hunt.progress.v1"
    private var stages: [String: GiftStage] = [:]
    private var pickups: [UUID: TimeInterval] = [:]
    private var deposits: [UUID: GiftPose] = [:]
    private var lastSeen: [UUID: TimeInterval] = [:]
    func clearTransient() { resting.removeAll(); pickups.removeAll(); deposits.removeAll(); lastSeen.removeAll() }
    func restore() {
        clearTransient()
        floorSpots=(UserDefaults.standard.data(forKey:"hunt.floor-spots").flatMap{try? JSONDecoder().decode([String:SIMD3<Float>].self,from:$0)}) ?? [:]
        stages = (UserDefaults.standard.data(forKey:key).flatMap {
            try? JSONDecoder().decode([String:GiftStage].self, from:$0)
        }) ?? [:]
    }
    func reset() { floorSpots.removeAll();persistSpots();stages.removeAll(); clearTransient(); UserDefaults.standard.removeObject(forKey:key) }
    func stage(_ id: UUID) -> GiftStage { stages[id.uuidString] ?? .hidden }
    private func set(_ stage: GiftStage, _ id: UUID) {
        stages[id.uuidString] = stage
        if let data = try? JSONEncoder().encode(stages) { UserDefaults.standard.set(data,forKey:key) }
    }
    func observe(_ id: UUID, pose: GiftPose?, home: SIMD3<Float>?, threshold: Float, cart: CartPose?) {
        guard let pose = pose else { deposits[id] = nil; return }
        if let seen=lastSeen[id],pose.time<=seen {return}
        if pose.time - (lastSeen[id] ?? pose.time) > 0.45 { pickups[id] = nil; deposits[id] = nil }
        lastSeen[id] = pose.time
        if stage(id) == .hidden {
            guard let home = home, (pose.movement ?? simd_distance(home,pose.position)) > threshold else { pickups[id] = nil; return }
            let start = pickups[id] ?? pose.time
            pickups[id] = start
            guard pose.time - start >= 0.16 else { return }
            set(.carried,id)
        }
        guard stage(id) == .carried, let cart = cart else { deposits[id] = nil; return }
        let p = cart.local(pose.position)
        let half = cart.size / 2
        guard abs(p.x) < half.x, abs(p.y) < half.y, abs(p.z) < half.z else { deposits[id] = nil; return }
        if let previous = deposits[id], simd_distance(previous.position,p) < 0.035 {
            if pose.time - previous.time >= 0.9 { set(.delivered,id); deposits[id] = nil }
        } else { deposits[id] = GiftPose(position:p,time:pose.time) }
    }
}

// Figure matching uses local Vision feature prints. Depth is estimated from the recorded
// width of the observed view; a rigid planar image anchor gives more accurate depth.
final class FigureFinder {
    private let queue = DispatchQueue(label:"hunt.figures",qos:.userInitiated)
    private let context = CIContext()
    private var exemplars: [(String,Float,VNFeaturePrintObservation)] = []
    private final class Track {
        let handler=VNSequenceRequestHandler()
        let request:VNTrackObjectRequest
        let width:Float
        var verified:TimeInterval
        var timestamp:TimeInterval
        init(box:CGRect,width:Float,time:TimeInterval){
            self.width=width; verified=time; timestamp=time
            request=VNTrackObjectRequest(detectedObjectObservation:VNDetectedObjectObservation(boundingBox:box))
            request.trackingLevel = .fast
        }
    }
    private var tracks:[String:Track]=[:]
    private var nextScan:TimeInterval=0
    private var cursor=0
    private var occupied=false
    private var generation=0
    private var nextTime:TimeInterval=0
    private(set) var poses:[String:GiftPose]=[:]
    private var enabled=false
    func resetTracks(){
        generation += 1
        poses.removeAll(); nextTime=0
        queue.async { self.tracks.removeAll();self.nextScan=0 }
    }
    func configure(_ photos:[HuntPhoto]) {
        resetTracks()
        let figures=photos.filter{$0.kind=="figure"}
        enabled = !figures.isEmpty
        queue.async {
            self.exemplars.removeAll()
            for photo in figures {
                guard let image=UIImage(data:photo.jpeg)?.cgImage else{continue}
                // Raw camera crops are saved in sensor orientation. Rotating the
                // iPhone to its other landscape side rotates the pixels by 180°.
                for orientation in [CGImagePropertyOrientation.up, .down] {
                    if let fp=self.feature(image,orientation:orientation) {
                        self.exemplars.append((photo.owner,photo.width,fp))
                    }
                }
            }
        }
    }
    private func feature(_ image:CGImage,orientation:CGImagePropertyOrientation = .up) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision1
        try? VNImageRequestHandler(cgImage:image,orientation:orientation,options:[:]).perform([request])
        return request.results?.first as? VNFeaturePrintObservation
    }
    func search(_ frame:ARFrame,seeds:[String:CGRect],allowed:Set<String>){
        guard enabled,!occupied,frame.timestamp>=nextTime else{return}
        occupied=true
        nextTime=frame.timestamp+0.055
        let ticket=generation,buffer=frame.capturedImage,camera=frame.camera.transform
        let k=frame.camera.intrinsics,time=frame.timestamp
        queue.async {
            let hits=autoreleasepool {self.detect(buffer,seeds:seeds,allowed:allowed,camera:camera,k:k,time:time)}
            DispatchQueue.main.async {
                if self.generation==ticket {
                    self.poses=self.poses.filter{allowed.contains($0.key) && time-$0.value.time<0.24}
                    self.poses.merge(hits){_,new in new}
                }
                self.occupied=false
            }
        }
    }

    private func detect(_ buffer:CVPixelBuffer,seeds:[String:CGRect],allowed:Set<String>,camera:simd_float4x4,k:simd_float3x3,time:TimeInterval)->[String:GiftPose] {
        let full=CIImage(cvPixelBuffer:buffer), extent=full.extent
        let w=extent.width,h=extent.height
        func normalized(_ r:CGRect)->CGRect {
            CGRect(x:r.minX/w,y:1-r.maxY/h,width:r.width/w,height:r.height/h)
        }
        func pixels(_ r:CGRect)->CGRect {
            CGRect(x:r.minX*w,y:(1-r.maxY)*h,width:r.width*w,height:r.height*h)
        }
        func match(_ r:CGRect,owner:String?)->(String,Float,Float)? {
            guard extent.contains(r),r.width>=18 else{return nil}
            let roi=CGRect(x:r.minX,y:h-r.maxY,width:r.width,height:r.height)
            let scale=min(1,256/r.width)
            let image=full.cropped(to:roi).transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            guard let cg=context.createCGImage(image,from:image.extent),let fp=feature(cg) else{return nil}
            var best:[String:(Float,Float)]=[:]
            for (id,width,ref) in exemplars where allowed.contains(id) {
                var d:Float=0
                guard (try? fp.computeDistance(&d,to:ref)) != nil,d<(best[id]?.0 ?? .infinity) else{continue}
                best[id]=(d,width)
            }
            let ranked=best.sorted{$0.value.0<$1.value.0}
            guard let first=ranked.first,owner==nil || first.key==owner,
                  first.value.0 < (owner==nil ? 11 : 14),
                  ranked.count==1 || ranked[1].value.0-first.value.0>(owner==nil ? 1 : 0.2) else{return nil}
            return (first.key,first.value.1,first.value.0)
        }
        var result:[String:GiftPose]=[:]
        func record(_ id:String,_ box:CGRect,_ width:Float) {
            let z=k.columns.0.x*width/Float(box.width)
            guard z>0.05,z<4 else{return}
            let point=camera*SIMD4((Float(box.midX)-k.columns.2.x)*z/k.columns.0.x,
                -(Float(box.midY)-k.columns.2.y)*z/k.columns.1.y,-z,1)
            var pose=GiftPose(position:SIMD3(point.x,point.y,point.z),time:time)
            if let seed=seeds[id] {
                // Compare with the reprojected anchor, so a phone pan alone is not a pickup.
                let shift=Float(hypot(box.midX-seed.midX,box.midY-seed.midY))
                let lateral=shift*width/Float(max(1,seed.width))
                let approach=max(0,k.columns.0.x*width/Float(seed.width)-z-0.045)
                pose.movement=max(lateral,approach)
            }
            result[id]=pose
        }
        // The sequence handler must learn the target from this exact buffer.
        // On the next frame the object may already have left its original box.
        func acquire(_ id:String,_ box:CGRect,_ width:Float)->Bool {
            let track=Track(box:normalized(box),width:width,time:time)
            do { try track.handler.perform([track.request],on:buffer) }
            catch {return false}
            guard let initial=track.request.results?.first as? VNDetectedObjectObservation,
                  initial.confidence>=0.48 else{return false}
            track.request.inputObservation=initial
            tracks[id]=track
            record(id,box,width)
            return true
        }
        for id in Array(tracks.keys) {
            guard let track=tracks[id],allowed.contains(id),time-track.timestamp<0.55 else{tracks[id]=nil;continue}
            do { try track.handler.perform([track.request],on:buffer) }
            catch {tracks[id]=nil;continue}
            guard let hit=track.request.results?.first as? VNDetectedObjectObservation,hit.confidence>=0.48 else {tracks[id]=nil;continue}
            let rect=pixels(hit.boundingBox)
            guard rect.width>=15,extent.contains(rect) else{tracks[id]=nil;continue}
            if time-track.verified>0.46 {
                if match(rect,owner:id) != nil {track.verified=time}
                else if time-track.verified>0.80 {tracks[id]=nil;continue}
            }
            track.request.inputObservation=hit
            track.timestamp=time
            record(id,rect,track.width)
        }
        guard time>=nextScan,tracks.count<3 else{return result}
        nextScan=time+(tracks.isEmpty ? 0.16 : 0.38)
        let nearby=seeds.filter{allowed.contains($0.key) && tracks[$0.key]==nil && extent.contains($0.value) && $0.value.width>=18}.sorted{$0.key<$1.key}
        if !nearby.isEmpty {
            let (id,box)=nearby[cursor%nearby.count];cursor+=1
            if match(box,owner:id) != nil,
               let width=exemplars.first(where:{$0.0==id})?.1,
               acquire(id,box,width) { return result }
        }
        guard exemplars.contains(where:{allowed.contains($0.0) && tracks[$0.0]==nil}) else{return result}
        let reduced=full.transformed(by:CGAffineTransform(scaleX:480/w,y:480/w))
        guard let image=context.createCGImage(reduced,from:reduced.extent) else{return result}
        let saliency=VNGenerateObjectnessBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cgImage:image).perform([saliency])
        for observation in (saliency.results?.first?.salientObjects ?? []).prefix(3) {
            let box=pixels(observation.boundingBox),span=max(box.width,box.height)
            let square=CGRect(x:box.midX-span/2,y:box.midY-span/2,width:span,height:span)
            guard let (id,width,_)=match(square,owner:nil),tracks[id]==nil else{continue}
            if acquire(id,square,width) {break}
        }
        return result
    }
}