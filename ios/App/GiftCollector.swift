import UIKit
import ARKit
import Vision
import CoreImage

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
        guard let pose = pose else { pickups[id] = nil; deposits[id] = nil; return }
        if pose.time - (lastSeen[id] ?? pose.time) > 0.5 { pickups[id] = nil; deposits[id] = nil }
        lastSeen[id] = pose.time
        if stage(id) == .hidden {
            guard let home = home, simd_distance(home,pose.position) > threshold else { pickups[id] = nil; return }
            let start = pickups[id] ?? pose.time
            pickups[id] = start
            guard pose.time - start >= 0.35 else { return }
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
    private var last: [String:CGRect] = [:]
    private var occupied = false
    private var generation = 0
    private var nextTime: TimeInterval = 0
    private(set) var poses: [String:GiftPose] = [:]
    private var enabled = false
    func configure(_ photos:[HuntPhoto]) {
        generation += 1
        poses.removeAll()
        let figures = photos.filter { $0.kind == "figure" }
        enabled = !figures.isEmpty
        queue.async {
            self.last.removeAll()
            self.exemplars = figures.compactMap { photo in
                guard let image = UIImage(data: photo.jpeg)?.cgImage, let print = self.feature(image) else { return nil }
                return (photo.owner,photo.width,print)
            }
        }
    }
    private func feature(_ image:CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision1
        try? VNImageRequestHandler(cgImage:image).perform([request])
        return request.results?.first as? VNFeaturePrintObservation
    }
    func search(_ frame:ARFrame, seeds:[String:CGRect]) {
        guard enabled, !occupied, frame.timestamp >= nextTime else { return }
        occupied = true
        nextTime = frame.timestamp + 0.15
        let ticket = generation
        let buffer = frame.capturedImage, camera = frame.camera.transform
        let k = frame.camera.intrinsics, time = frame.timestamp
        queue.async {
            let hits = self.detect(buffer,seeds:seeds,camera:camera,k:k,time:time)
            DispatchQueue.main.async {
                if self.generation == ticket { self.poses = hits }
                self.occupied = false
            }
        }
    }
    private func detect(_ buffer:CVPixelBuffer,seeds:[String:CGRect],camera:simd_float4x4,k:simd_float3x3,time:TimeInterval) -> [String:GiftPose] {
        let full = CIImage(cvPixelBuffer:buffer)
        let extent = full.extent
        let reduced = full.transformed(by:CGAffineTransform(scaleX:480/extent.width,y:480/extent.width))
        guard let image = context.createCGImage(reduced,from:reduced.extent) else { return [:] }
        let saliency = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cgImage:image).perform([saliency])
        let boxes = saliency.results?.first?.salientObjects?.map(\.boundingBox) ?? []
        var candidates = boxes.prefix(4).map { b in
            CGRect(x:b.minX*extent.width,y:(1-b.maxY)*extent.height,width:b.width*extent.width,height:b.height*extent.height)
        }
        candidates += Array(last.values) + Array(seeds.values)
        var hits:[String:GiftPose] = [:], scores:[String:Float] = [:]
        for rect in candidates {
            let span = max(rect.width,rect.height)
            guard span >= 12 else { continue }
            let square = CGRect(x:rect.midX-span/2,y:rect.midY-span/2,width:span,height:span)
            guard extent.contains(square) else { continue }
            let scale = CGFloat(image.width)/extent.width
            guard let crop = image.cropping(to:square.applying(CGAffineTransform(scaleX:scale,y:scale))), let fp = feature(crop) else { continue }
            var matches:[String:(Float,Float)] = [:]
            for (id,width,ref) in exemplars {
                var d:Float = 0
                guard (try? fp.computeDistance(&d,to:ref)) != nil, d < (matches[id]?.0 ?? .infinity) else { continue }
                matches[id] = (d,width)
            }
            let ranked = matches.sorted { $0.value.0 < $1.value.0 }
            guard let best = ranked.first, best.value.0 < 11,
                  ranked.count == 1 || ranked[1].value.0 - best.value.0 > 1,
                  best.value.0 < (scores[best.key] ?? .infinity) else { continue }
            let depth = k.columns.0.x*best.value.1/Float(span)
            guard depth > 0.05, depth < 4 else { continue }
            let point = camera * SIMD4((Float(rect.midX)-k.columns.2.x)*depth/k.columns.0.x,
                -(Float(rect.midY)-k.columns.2.y)*depth/k.columns.1.y,-depth,1)
            scores[best.key] = best.value.0
            hits[best.key] = GiftPose(position:SIMD3(point.x,point.y,point.z),time:time)
            last[best.key] = square
        }
        return hits
    }
}
