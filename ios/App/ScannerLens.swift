import ARKit
import MetalKit
final class ScannerLens: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var surface: CAMetalLayer { layer as! CAMetalLayer }
    var device: MTLDevice? { surface.device }
    private let worker=DispatchQueue(label:"quest.camera.render",qos:.userInitiated)
    private var inFlight=false
    private var generation=0
    private var lastStamp:TimeInterval = -1
    static func stalled(since:TimeInterval,now:TimeInterval)->Bool {now-since>=0.35}
    private var lastProgress:TimeInterval?
    private(set) var bypassed=false
    private var active=false

    var onPresent:((Double)->Void)?
    func stop() {
        if active { generation += 1 }
        active=false
        lastProgress=nil
        isHidden=true
    }
    func retry() {stop();bypassed=false}
    override func layoutSubviews(){
        super.layoutSubviews()
        guard !bounds.isEmpty else{return}
        let scale=min(contentScaleFactor,1280/max(bounds.width,bounds.height))
        let size=CGSize(width:round(bounds.width*scale),height:round(bounds.height*scale))
        if surface.drawableSize != size {stop();surface.drawableSize=size}
    }
    private var pipeline:MTLRenderPipelineState?
    private var queue:MTLCommandQueue?
    private var cache:CVMetalTextureCache?
    var strength:Float = 0.13
    var available:Bool { pipeline != nil && cache != nil && queue != nil }
    var effects = SIMD3<Float>.zero
    init(){
        let gpu=MTLCreateSystemDefaultDevice()
        super.init(frame:.zero)
        isUserInteractionEnabled=false;isHidden=true
        surface.device=gpu
        surface.pixelFormat = .bgra8Unorm
        surface.framebufferOnly=true
        surface.allowsNextDrawableTimeout=true
        guard let gpu=gpu,
              let lib=try? gpu.makeLibrary(source:Self.kernel,options:nil) else{return}
        let desc=MTLRenderPipelineDescriptor()
        desc.vertexFunction=lib.makeFunction(name:"scannerVertex")
        desc.fragmentFunction=lib.makeFunction(name:"scannerFragment")
        desc.colorAttachments[0].pixelFormat=surface.pixelFormat
        pipeline=try? gpu.makeRenderPipelineState(descriptor:desc)
        queue=gpu.makeCommandQueue()
        CVMetalTextureCacheCreate(nil,nil,gpu,nil,&cache)
    }
    required init(coder:NSCoder){fatalError()}
    func warp(_ p:CGPoint)->CGPoint {
        guard available,!isHidden else{return p}
        let w=bounds.width,h=bounds.height, dx=p.x-w/2,dy=p.y-h/2
        let radius=4*(dx*dx+dy*dy)/max(1,w*w+h*h)
        let k=CGFloat(strength),factor=(1-k*min(radius,1))/(1-k)
        return CGPoint(x:w/2+dx*factor,y:h/2+dy*factor)
    }
    func render(_ frame:ARFrame,orientation:UIInterfaceOrientation) {
        guard available,!bypassed,!bounds.isEmpty,let cache,let pipeline,let queue else {stop();return}
        layoutIfNeeded()
        let now=CACurrentMediaTime()
        if let lastProgress,Self.stalled(since:lastProgress,now:now) {bypassed=true;stop();return}
        if !active {active=true; lastProgress=now}
        guard !inFlight,frame.timestamp != lastStamp else{return}
        lastStamp=frame.timestamp
        let buffer=frame.capturedImage
        guard CVPixelBufferGetPlaneCount(buffer)==2 else{stop();return}
        let t=frame.displayTransform(for:orientation,viewportSize:bounds.size).inverted()
        let w=Float(bounds.width),h=Float(bounds.height),r=sqrt(w*w+h*h)
        var uniforms=[SIMD4<Float>(Float(t.a),Float(t.c),Float(t.tx),0),SIMD4<Float>(Float(t.b),Float(t.d),Float(t.ty),0),SIMD4<Float>(2*w/r,2*h/r,strength,0)]
        uniforms.append(SIMD4(effects,Float(frame.timestamp.truncatingRemainder(dividingBy:120))))
        // Snapshot value types and pixel buffers only. Neither ARFrame nor UIKit
        // belongs on the worker. Drop intervening frames instead of queuing them.
        let report=onPresent
        let token=generation, layer=surface, constants=uniforms
        inFlight=true
        let finish:(Bool)->Void = { [weak self] ok in
            DispatchQueue.main.async {
                guard let self else{return}
                self.inFlight=false
                guard token==self.generation else{return}
                let end=CACurrentMediaTime()
                guard ok,!ScannerLens.stalled(since:now,now:end) else{self.bypassed=true;self.stop();return}
                self.lastProgress=end
                self.isHidden=false
            }
        }
        worker.async {
            autoreleasepool {
                func texture(_ image:CVPixelBuffer,_ format:MTLPixelFormat,_ index:Int)->CVMetalTexture? {
                    let planar=CVPixelBufferIsPlanar(image)
                    let w=planar ? CVPixelBufferGetWidthOfPlane(image,index) : CVPixelBufferGetWidth(image)
                    let h=planar ? CVPixelBufferGetHeightOfPlane(image,index) : CVPixelBufferGetHeight(image)
                    var ref:CVMetalTexture?
                    CVMetalTextureCacheCreateTextureFromImage(nil,cache,image,nil,format,w,h,index,&ref)
                    return ref
                }
                guard let luma=texture(buffer,.r8Unorm,0),let chroma=texture(buffer,.rg8Unorm,1),
                      let target=layer.nextDrawable(),let command=queue.makeCommandBuffer() else{finish(false);return}
                let refs=[luma,chroma]
                let pass=MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture=target.texture
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                guard let encoder=command.makeRenderCommandEncoder(descriptor:pass) else{finish(false);return}
                encoder.setRenderPipelineState(pipeline)
                for i in refs.indices {encoder.setFragmentTexture(CVMetalTextureGetTexture(refs[i]),index:i)}
                let args=constants
                args.withUnsafeBufferPointer{encoder.setFragmentBytes($0.baseAddress!,length:$0.count*16,index:0)}
                encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
                encoder.endEncoding()
                command.addCompletedHandler { result in
                    withExtendedLifetime(refs){}
                    finish(result.status == .completed)
                }
                #if !targetEnvironment(simulator)
                if let report {
                    target.addPresentedHandler { drawable in
                        let time=drawable.presentedTime
                        DispatchQueue.main.async { report(time) }
                    }
                }
                #endif
                command.present(target)
                command.commit()
            }
        }
    }
}

extension ScannerLens {
    private static let kernel = """
#include <metal_stdlib>
using namespace metal;
struct V {float4 pos [[position]];float2 uv;};
vertex V scannerVertex(uint n [[vertex_id]]) {
    float2 p=float2((n<<1)&2,n&2);
    return {float4(p*float2(2,-2)+float2(-1,1),0,1),p};
}
fragment float4 scannerFragment(V v [[stage_in]],texture2d<float> y [[texture(0)]],texture2d<float> cbcr [[texture(1)]],constant float4 *u [[buffer(0)]]) {
    float2 output=(v.uv-.5)*u[2].xy, source=output;
    for(int i=0;i<5;i++){source=output*(1.-u[2].z)/(1.-u[2].z*dot(source,source));}
    float2 coord=source/u[2].xy+.5;
    float time=u[3].w, grain=u[3].z, radius=dot(source,source);
    float band=floor(coord.y*86.);
    float pulse=smoothstep(.975,1.,sin(time*2.7))*smoothstep(.72,1.,sin(band*41.+floor(time*18.)));
    float2 baseCoord=coord;
    coord.x+=pulse*grain*.005*smoothstep(.04,.4,radius);
    float2 uv=float2(dot(u[0].xyz,float3(coord,1)),dot(u[1].xyz,float3(coord,1)));
    constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
    float l=y.sample(s,uv).r;float2 c=cbcr.sample(s,uv).rg-.5;
    float3 rgb=l+float3(1.402*c.y,-.344136*c.x-.714136*c.y,1.772*c.x);
    float lighting=u[3].y;
    if(grain>0.){
        float2 offset=(uv-.5)*radius*.006*grain;
        rgb.r+=y.sample(s,uv+offset).r-l;
        rgb.b+=y.sample(s,uv-offset).r-l;
    }
    // Grade only the original pixels. Preserve outlines and real occlusion.
    float3 grade=mix(float3(l),rgb,.85);
    grade=(grade-.38)*1.13+.38;
    grade+=float3(-.035,.004,.065)*(1.-l)+float3(.075,.035,-.04)*l;
    rgb=mix(rgb,grade,u[3].x);
    float spot=exp(-5.4*radius);
    float3 lit=rgb*mix(float3(.29,.32,.49),float3(1.15,1.05,.84),spot);
    lit+=float3(.065,.046,.017)*spot;
    rgb=mix(rgb,lit,lighting);
    float hash=fract(52.982*fract(dot(floor(v.pos.xy),float2(.06711,.005837))+floor(time*18.)*.013));
    rgb+=grain*((hash-.5)*.045-.014*sin(v.pos.y*2.094));
    return float4(saturate(rgb*(1.-.61*lighting*radius)),1);
}
"""
}
