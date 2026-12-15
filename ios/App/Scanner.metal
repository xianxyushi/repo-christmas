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
