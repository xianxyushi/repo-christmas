import ARKit
import MetalKit
final class ScannerLens: MTKView {
    private var pipeline:MTLRenderPipelineState?
    private var queue:MTLCommandQueue?
    private var cache:CVMetalTextureCache?
    var strength:Float = 0.13
    var available:Bool { pipeline != nil && cache != nil }
    init(){
        let gpu=MTLCreateSystemDefaultDevice()
        super.init(frame:.zero,device:gpu)
        isUserInteractionEnabled=false;isPaused=true
        guard let gpu=gpu,
              let lib=try? gpu.makeLibrary(source:Self.kernel,options:nil) else{return}
        let desc=MTLRenderPipelineDescriptor()
        desc.vertexFunction=lib.makeFunction(name:"scannerVertex")
        desc.fragmentFunction=lib.makeFunction(name:"scannerFragment")
        desc.colorAttachments[0].pixelFormat=colorPixelFormat
        pipeline=try? gpu.makeRenderPipelineState(descriptor:desc)
        queue=gpu.makeCommandQueue()
        CVMetalTextureCacheCreate(nil,nil,gpu,nil,&cache)
    }
    required init(coder:NSCoder){fatalError()}
    func warp(_ p:CGPoint)->CGPoint {
        guard available else{return p}
        let w=bounds.width,h=bounds.height, dx=p.x-w/2,dy=p.y-h/2
        let radius=4*(dx*dx+dy*dy)/max(1,w*w+h*h)
        let k=CGFloat(strength),factor=(1-k*min(radius,1))/(1-k)
        return CGPoint(x:w/2+dx*factor,y:h/2+dy*factor)
    }
    func render(_ frame:ARFrame,orientation:UIInterfaceOrientation) {
        guard !bounds.isEmpty,let cache=cache,let pipeline=pipeline,let command=queue?.makeCommandBuffer() else{return}
        let buffer=frame.capturedImage
        guard CVPixelBufferGetPlaneCount(buffer)==2 else{return}
        var refs:[CVMetalTexture]=[]
        for i in 0...1 {
            var ref:CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil,cache,buffer,nil,i==0 ? .r8Unorm : .rg8Unorm,CVPixelBufferGetWidthOfPlane(buffer,i),CVPixelBufferGetHeightOfPlane(buffer,i),i,&ref)
            guard let ref=ref else{return};refs.append(ref)
        }
        guard let drawable=currentDrawable, let pass=currentRenderPassDescriptor,let encoder=command.makeRenderCommandEncoder(descriptor:pass) else{return}
        let t=frame.displayTransform(for:orientation,viewportSize:bounds.size).inverted()
        let w=Float(bounds.width),h=Float(bounds.height),r=sqrt(w*w+h*h)
        let uniforms=[SIMD4<Float>(Float(t.a),Float(t.c),Float(t.tx),0),SIMD4<Float>(Float(t.b),Float(t.d),Float(t.ty),0),SIMD4<Float>(2*w/r,2*h/r,strength,0)]
        encoder.setRenderPipelineState(pipeline)
        for i in 0...1 {encoder.setFragmentTexture(CVMetalTextureGetTexture(refs[i]),index:i)}
        uniforms.withUnsafeBufferPointer{encoder.setFragmentBytes($0.baseAddress!,length:48,index:0)}
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3);encoder.endEncoding()
        command.addCompletedHandler{[refs] _ in withExtendedLifetime(refs){} }
        command.present(drawable);command.commit()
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
    float2 uv=float2(dot(u[0].xyz,float3(coord,1)),dot(u[1].xyz,float3(coord,1)));
    constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
    float l=y.sample(s,uv).r;float2 c=cbcr.sample(s,uv).rg-.5;
    float3 rgb=l+float3(1.402*c.y,-.344136*c.x-.714136*c.y,1.772*c.x);
    float shade=1.-.24*dot(source,source);
    return float4(saturate(rgb*shade),1);
}
"""
}
