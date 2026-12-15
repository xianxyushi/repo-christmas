import Vision
import ARKit

// Reconstruct the four corners of an open rim at a common world height.
// Ray intersections with a horizontal plane give the shape up to one scale factor.
final class CartVision {
    private let queue=DispatchQueue(label:"hunt.cart.rim",qos:.userInitiated)
    private var running=false
    private var next:TimeInterval=0
    private var epoch=0
    private var pending:(CartPose,TimeInterval)?
    private(set) var result:(CartPose,TimeInterval)?
    func clear(){epoch+=1;result=nil;pending=nil}
    func update(_ frame:ARFrame,size:SIMD3<Float>){
        guard !running,frame.timestamp>=next else{return}
        running=true;let ticket=epoch,time=frame.timestamp;next=time+0.12
        let image=frame.capturedImage, k=frame.camera.intrinsics, t=frame.camera.transform
        let prior=result
        queue.async{
            let req=VNDetectRectanglesRequest()
            req.maximumObservations=12;req.minimumSize=0.07;req.minimumAspectRatio=0.18
            req.quadratureTolerance=42;req.minimumConfidence=0.55
            try? VNImageRequestHandler(cvPixelBuffer:image).perform([req])
            let width=Float(CVPixelBufferGetWidth(image)),height=Float(CVPixelBufferGetHeight(image))
            var found:[CartPose]=[]
            for rect in req.results ?? [] {
                var corners:[SIMD3<Float>]=[]
                for p in [rect.topLeft,rect.topRight,rect.bottomRight,rect.bottomLeft] {
                    let dir=t*SIMD4((Float(p.x)*width-k.columns.2.x)/k.columns.0.x,
                        -(Float(1-p.y)*height-k.columns.2.y)/k.columns.1.y,-1,0)
                    guard dir.y < -0.10 else{break}
                    corners.append(SIMD3(dir.x,dir.y,dir.z) / -dir.y)
                }
                guard corners.count==4 else{continue}
                let a=corners[1]-corners[0], b=corners[3]-corners[0]
                let la=simd_length(a),lb=simd_length(b)
                guard min(la,lb)>0.01,abs(simd_dot(a,b)/(la*lb))<0.17,
                      simd_distance(corners[0]+corners[2],corners[1]+corners[3]) < min(la,lb)*0.20 else{continue}
                let expected=max(size.x,size.z)/min(size.x,size.z)
                guard abs(log(max(la,lb)/min(la,lb)/expected)) < 0.18 else{continue}
                let scale=(max(size.x,size.z)/max(la,lb)+min(size.x,size.z)/min(la,lb))*0.5
                let origin=SIMD3(t.columns.3.x,t.columns.3.y,t.columns.3.z)
                let center=origin+corners.reduce(SIMD3<Float>.zero,+)*(scale/4)-SIMD3(0,size.y/2,0)
                guard simd_distance(center,origin)<2.5 else{continue}
                let axis=(la>lb)==(size.z>size.x) ? a : b
                if found.allSatisfy({simd_distance($0.center,center)>0.08}){
                    found.append(CartPose(center:center,axis:axis,dimensions:size))
                }
            }
            let match:CartPose?
            if found.count==1 {match=found.first}
            else if let old=prior,time-old.1<0.45 {
                let near=found.filter{simd_distance($0.center,old.0.center)<0.14}
                match=near.count==1 ? near[0] : nil
            } else {match=nil}
            DispatchQueue.main.async{
                self.running=false
                guard ticket==self.epoch else{return}
                guard let pose=match else{self.pending=nil;self.result=nil;return}
                if let p=self.pending,simd_distance(p.0.center,pose.center)<0.16,time-p.1<0.6 {self.result=(pose,time)}
                else{self.result=nil}
                self.pending=(pose,time)
            }
        }
    }
}
