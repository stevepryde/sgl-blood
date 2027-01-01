// SPDX-License-Identifier: MIT OR Apache-2.0
#include "DrawCommon.slang"
struct RibbonGpuNode { float4 pos_arc; float4 up_width; float4 color; float4 age_flags; };
struct RibbonUniform {
    VfxMatrices camera;
    float4 eye_lifetime;
    float4 start_color;
    float4 end_color;
    float4 width_fades;
    float4 offset_uv;
    uint4 modes;
};
[[vk::binding(0,0)]] ConstantBuffer<RibbonUniform> draw;
[[vk::binding(1,0)]] StructuredBuffer<RibbonGpuNode> nodes;
[[vk::binding(2,0)]] StructuredBuffer<uint4> segments;
[[vk::binding(3,0)]] DepthTexture2D scene_depth;
[[vk::binding(4,0)]] Texture2D<float4> ribbon_tex;
[[vk::binding(5,0)]] SamplerState ribbon_sampler;
float3 safe_unit(float3 d,float3 fallback) {
    let len2=dot(d,d);
    if(len2<=1e-12) return fallback;
    return d*rsqrt(len2);
}
float3 tangent_at(float3 pos,uint idx,uint first,uint last) {
    let plus=safe_unit(nodes[min(idx+1u,last)].pos_arc.xyz-pos,float3(0));
    let minus=safe_unit(pos-nodes[max(idx,first+1u)-1u].pos_arc.xyz,float3(0));
    let t=plus+minus;
    if(dot(t,t)>1e-8) return normalize(t);
    if(dot(plus,plus)>0.5) return plus;
    if(dot(minus,minus)>0.5) return minus;
    return float3(0,0,-1);
}
[shader("vertex")]
VfxVertex vfx_ribbon_vs(uint vid:SV_VertexID,uint inst:SV_VulkanInstanceID) {
    let corner=vfx_corner(vid);
    let seg=segments[inst];
    let idx=seg.x+uint(corner.x);
    let node=nodes[idx];
    var pos=node.pos_arc.xyz;
    let tangent=tangent_at(pos,idx,seg.y,seg.z);
    let view=view_matrix(draw.camera);
    let surface=draw.modes.x==1u;
    let ref_x=surface ? float3(1,0,0) : sgl_mat4_row(view,0u).xyz;
    let ref_y=surface ? float3(0,0,1) : sgl_mat4_row(view,1u).xyz;
    let surf_n=safe_unit(node.up_width.xyz,float3(0,1,0));
    let to_cam=safe_unit(draw.eye_lifetime.xyz-pos,sgl_mat4_row(view,2u).xyz);
    var s_raw=cross(tangent,surface ? surf_n : to_cam);
    if(dot(s_raw,s_raw)<1e-8) {
        let ref_axis=select(abs(dot(tangent,ref_x))<0.9,ref_x,ref_y);
        s_raw=cross(tangent,ref_axis);
    }
    if(surface) pos+=surf_n*draw.offset_uv.x;
    let t=saturate(node.age_flags.x/draw.eye_lifetime.w);
    let width=node.up_width.w*lerp(draw.width_fades.x,draw.width_fades.y,t);
    pos+=normalize(s_raw)*((corner.y-0.5)*width);
    let eye=sgl_mul_mat4(view,float4(pos,1));
    let uv=float2(node.pos_arc.w*draw.offset_uv.y+draw.offset_uv.z,corner.y);
    return VfxVertex(sgl_mul_mat4(projection_matrix(draw.camera),eye),uv,
        node.color*lerp(draw.start_color,draw.end_color,t),float3(max(-eye.z,0.0),t,envelope(t,draw.width_fades.zw)));
}
VfxSample ribbon(VfxVertex i,float4 texel) {
    return composite(i,texel,scene_depth,draw.camera,draw.offset_uv.w,asfloat(draw.modes.z),draw.modes.y);
}
VfxSample procedural(VfxVertex i) {
    let q=2.0*i.uv.y-1.0;
    let edge=saturate(1.0-q*q);
    let foam=0.8+0.2*sin(i.uv.x*31.41593+q*4.0);
    return ribbon(i,float4(1,1,1,edge*edge*foam));
}
[shader("fragment")]
float4 vfx_ribbon_proc_fs(VfxVertex i):SV_Target0 { return procedural(i).color; }
[shader("fragment")]
VfxOutput vfx_ribbon_proc_reactive_fs(VfxVertex i) {
    let s=procedural(i);
    return VfxOutput(s.color,s.reactive);
}
[shader("fragment")]
float4 vfx_ribbon_tex_fs(VfxVertex i):SV_Target0 { return ribbon(i,ribbon_tex.Sample(ribbon_sampler,i.uv)).color; }
[shader("fragment")]
VfxOutput vfx_ribbon_tex_reactive_fs(VfxVertex i) {
    let s=ribbon(i,ribbon_tex.Sample(ribbon_sampler,i.uv));
    return VfxOutput(s.color,s.reactive);
}
