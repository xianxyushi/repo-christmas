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
    var floorLevel:Float?
    var openings:[SIMD4<Float>]=[]
    // Bounds of observed planar surfaces, in world space. Discard old data each frame.
    private func blockers(_ frame:ARFrame)->[SIMD4<Float>] {
        let eye=frame.camera.transform.columns.3
        var output:[SIMD4<Float>]=[]
        let planes=frame.anchors.compactMap{$0 as? ARPlaneAnchor}.filter{
            $0.planeExtent.width>0.18 && $0.planeExtent.height>0.18
        }.sorted{
            simd_distance_squared($0.transform.columns.3,eye)<simd_distance_squared($1.transform.columns.3,eye)
        }
        for plane in planes {
            let center=plane.transform*SIMD4(plane.center,1)
            if plane.alignment == .horizontal && center.y<(floorLevel ?? 0)+0.10 {continue}
            let extent=plane.planeExtent
            let rotation=simd_quatf(angle:extent.rotationOnYAxis,axis:SIMD3<Float>(0,1,0))
            let basis=plane.transform*simd_float4x4(rotation)
            var x=basis.columns.0,z=basis.columns.2
            x.w=extent.width*0.47;z.w=extent.height*0.47
            output.append(center);output.append(x);output.append(z)
            if output.count==24 {break}
        }
        return output
    }
    var corners:[SIMD2<Float>]=[]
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
        // Use the unwarped camera projection to generate a world ray per pixel.
        // Parameter t along a ray is axial depth in metres, as in sceneDepth.
        let camera=frame.camera
        let inverseView=camera.viewMatrix(for:orientation).inverse
        let inverseProjection=camera.projectionMatrix(for:orientation,viewportSize:bounds.size,zNear:0.02,zFar:50).inverse
        func ray(_ x:Float,_ y:Float)->SIMD4<Float>{
            var p=inverseProjection * SIMD4<Float>(x,y,0.5,1)
            p /= -p.z
            p.w=0
            return inverseView*p
        }
        let origin=ray(-1,1)
        let count = floorLevel != nil && corners.count <= 32 && effects.x > 0 ? corners.count : 0
        let depthMap:CVPixelBuffer? = count>=3 ? (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap : nil
        var uniforms=[SIMD4<Float>(Float(t.a),Float(t.c),Float(t.tx),0),SIMD4<Float>(Float(t.b),Float(t.d),Float(t.ty),0),SIMD4<Float>(2*w/r,2*h/r,strength,0)]
        uniforms.append(SIMD4(effects,Float(frame.timestamp.truncatingRemainder(dividingBy:120))))
        uniforms.append(inverseView.columns.3)
        uniforms.append(origin)
        uniforms.append(ray(1,1)-origin)
        uniforms.append(ray(-1,-1)-origin)
        let surfaces = depthMap == nil && count>=3 ? blockers(frame) : []
        uniforms.append(SIMD4(floorLevel ?? 0,Float(count),depthMap == nil ? 0 : 1,Float(openings.count)))
        uniforms.append(SIMD4<Float>(Float(surfaces.count/3),0,0,0))
        for i in 0..<count {
            let a=corners[i], b=corners[(i+1)%count]
            uniforms.append(SIMD4(a.x,a.y,b.x-a.x,b.y-a.y))
        }
        uniforms.append(contentsOf:openings)
        uniforms.append(contentsOf:surfaces)
        // Snapshot value types and pixel buffers only. Neither ARFrame nor UIKit
        // belongs on the worker. Drop intervening frames instead of queuing them.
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
                let depth=depthMap.flatMap{texture($0,.r32Float,0)}
                let refs=[luma,chroma,depth ?? luma]
                let pass=MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture=target.texture
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                guard let encoder=command.makeRenderCommandEncoder(descriptor:pass) else{finish(false);return}
                encoder.setRenderPipelineState(pipeline)
                for i in refs.indices {encoder.setFragmentTexture(CVMetalTextureGetTexture(refs[i]),index:i)}
                var args=constants
                if depth == nil {args[8].z=0}
                args.withUnsafeBufferPointer{encoder.setFragmentBytes($0.baseAddress!,length:$0.count*16,index:0)}
                encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
                encoder.endEncoding()
                command.addCompletedHandler { result in
                    withExtendedLifetime(refs){}
                    finish(result.status == .completed)
                }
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
fragment float4 scannerFragment(V v [[stage_in]],texture2d<float> y [[texture(0)]],texture2d<float> cbcr [[texture(1)]],texture2d<float> depth [[texture(2)]],constant float4 *u [[buffer(0)]]) {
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
    // Clip the room at its nearest boundary. Never draw the next room.
    int n=int(u[8].y);
    if(n>=3) {
        float3 eye=u[4].xyz;
        float3 d=u[5].xyz+baseCoord.x*u[6].xyz+baseCoord.y*u[7].xyz;
        float wall=100.,along=0.;
        for(int i=0;i<n;++i){
            float2 a=u[10+i].xy-eye.xz,e=u[10+i].zw;
            float denom=d.x*e.y-d.z*e.x;
            if(abs(denom)<.00001)continue;
            float dist=(a.x*e.y-a.y*e.x)/denom;
            float f=(a.x*d.z-a.y*d.x)/denom;
            if(f>=0. && f<=1. && dist>.01 && dist<wall){wall=dist;along=f*length(e);}
        }
        float ground=d.y<-.001 ? (u[8].x-eye.y)/d.y : 100.;
        float t=min(ground,wall);
        float3 p=eye+t*d;
        float h=p.y-u[8].x;
        if(t>.08 && t<8. && h>=-.005 && h<2.8){
            float mask=.40;
            int doors=int(u[8].w);
            if(wall<=ground){
                for(int j=0;j<doors;++j){
                    float4 opening=u[10+n+j];
                    float outside=max(distance(p.xz,opening.xy)-opening.z,h-opening.w);
                    mask*=smoothstep(0.,.025,outside);
                }
            }
            if(u[8].z>0.) {
                float observed=depth.sample(s,uv,level(0.)).r;
                mask*=(isfinite(observed) && observed>0.) ? 2.5*(1.-smoothstep(.075,.21,abs(observed-t))) : 0.;
            } else {
                for(int j=0;j<int(u[9].x);++j){
                    int k=10+n+doors+3*j;
                    float4 axisX=u[k+1],axisZ=u[k+2];
                    float3 normal=cross(axisX.xyz,axisZ.xyz);
                    float3 delta=u[k].xyz-eye;
                    float cosine=dot(normal,d);
                    if(abs(cosine)<.001)continue;
                    float hit=dot(normal,delta)/cosine;
                    if(hit<.02 || hit>=t-.08)continue;
                    float3 local=hit*d-delta;
                    float edge=max(abs(dot(local,axisX.xyz))-axisX.w,abs(dot(local,axisZ.xyz))-axisZ.w);
                    mask*=smoothstep(-.02,.04,edge);
                }
            }
            float2 tile=ground<wall ? p.xz/.62 : float2(along/.85,h/1.1);
            float2 border=abs(fract(tile+.5)-.5);
            float seam=1.-smoothstep(.003,.011+t*.002,min(border.x,border.y));
            float2 cell=floor(tile);
            float wear=fract(sin(dot(cell,float2(17.2,45.1)))*283.7);
            float bolt=1.-smoothstep(.009,.015+t*.001,length(border-.046));
            float3 material=rgb*float3(.82,.88,1.08)*(.94+.09*wear-.49*seam-.40*bolt);
            float bevel=1.-smoothstep(.001,.006,abs(min(border.x,border.y)-.016));
            material+=float3(.058,.071,.089)*bevel;
            if(wall<=ground){
                material*=.74+.26*smoothstep(.04,.48,h);
                float lamp=(1.-smoothstep(.012,.024,abs(h-1.42)))*(1.-smoothstep(.09,.10,abs(fract(along/2.55)-.5)));
                material+=lamp*float3(1.,.51,.07);
            }
            if(wall<=ground && h<.18){
                material*=.52;
                float stripe=smoothstep(.46,.51,fract((along+h)*4.));
                if(h>.046 && h<.125)material+=float3(.77,.39,.04)*stripe*(.32+l);
            }
            rgb=mix(rgb,material,mask*u[3].x*(1.-smoothstep(4.,8.,t)));
        }
    }
    float spot=exp(-4.3*radius);
    float3 lit=rgb*mix(float3(.51,.57,.76),float3(1.13,1.04,.87),spot);
    lit+=float3(.065,.046,.017)*spot;
    rgb=mix(rgb,lit,lighting);
    float hash=fract(52.982*fract(dot(floor(v.pos.xy),float2(.06711,.005837))+floor(time*18.)*.013));
    rgb+=grain*((hash-.5)*.045-.014*sin(v.pos.y*2.094));
    return float4(saturate(rgb*(1.-.42*lighting*radius)),1);
}
"""
}
