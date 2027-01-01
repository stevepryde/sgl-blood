// SPDX-License-Identifier: MIT OR Apache-2.0
#include "DrawCommon.slang"
struct ParticleDrawUniform {
    VfxMatrices camera;
    float4 start_color;
    float4 end_color;
    float4 size_fades;
    float4 stretch_params;
    uint4 grid_mode;
};
[[vk::binding(0,0)]] ConstantBuffer<ParticleDrawUniform> draw;
[[vk::binding(1,0)]] StructuredBuffer<uint4> state;
[[vk::binding(2,0)]] DepthTexture2D scene_depth;
[[vk::binding(3,0)]] Texture2D<float4> flipbook_tex;
[[vk::binding(4,0)]] SamplerState flipbook_sampler;

VfxVertex quad(uint vid,uint inst) {
    let base=1u+3u*inst;
    let p=asfloat(state[base]);
    let v=asfloat(state[base+1u]);
    let appearance=state[base+2u];
    let t=saturate(p.w/max(v.w,1e-6));
    let r=asfloat(appearance.x)*lerp(draw.size_fades.x,draw.size_fades.y,t);
    let view=view_matrix(draw.camera);
    let cam_right=sgl_mat4_row(view,0u).xyz;
    let cam_up=sgl_mat4_row(view,1u).xyz;
    let v2d=float2(dot(v.xyz,cam_right),dot(v.xyz,cam_up));
    let v_proj=sqrt(dot(v2d,v2d));
    var axis_right = cam_right;
    var axis_up = cam_up;
    var half_extents = float2(r, r);
    if (draw.stretch_params.x > 0.0 && v_proj >= 1e-4) {
        let dir2 = v2d / v_proj;
        axis_up = cam_right * dir2.x + cam_up * dir2.y;
        axis_right = cam_right * dir2.y - cam_up * dir2.x;
        let extra = min(0.5 * v_proj * draw.stretch_params.x, r * max(draw.stretch_params.y - 1.0, 0.0));
        half_extents.y = r + extra;
    }
    let uv=vfx_corner(vid);
    let offset=(uv*2.0-1.0)*half_extents;
    let pos=p.xyz+axis_right*offset.x-axis_up*offset.y;
    let eye=sgl_mul_mat4(view,float4(pos,1));
    let tint=float4((uint4(appearance.w)>>uint4(0,8,16,24))&255u)/255.0;
    return VfxVertex(sgl_mul_mat4(projection_matrix(draw.camera),eye),uv,
        tint*lerp(draw.start_color,draw.end_color,t),float3(max(-eye.z,0.0),t,envelope(t,draw.size_fades.zw)));
}
[shader("vertex")]
VfxVertex vfx_particle_orb_vs(uint v:SV_VertexID,uint i:SV_VulkanInstanceID) { return quad(v,i); }
[shader("vertex")]
VfxVertex vfx_particle_image_vs(uint v:SV_VertexID,uint i:SV_VulkanInstanceID) { return quad(v,i); }
VfxSample particle(VfxVertex i,float4 texel) {
    return composite(i,texel,scene_depth,draw.camera,draw.stretch_params.z,draw.stretch_params.w,draw.grid_mode.w);
}
VfxSample orb(VfxVertex i) {
    let q=2.0*i.uv-1.0;
    let k=max(0.0,1.0-dot(q,q));
    return particle(i,float4(1,1,1,k*k));
}
float2 cell_uv(uint c,uint2 grid,float2 uv,float2 inset) {
    let origin=float2(c%grid.x,c/grid.x);
    return lerp(origin/float2(grid)+inset,(origin+1.0)/float2(grid)-inset,uv);
}
VfxSample atlas(VfxVertex i) {
    let t=i.depth_age_envelope.y;
    let grid=max(draw.grid_mode.xy,uint2(1u));
    let n=grid.x*grid.y;
    let f=clamp(t*float(n-1u),0.0,float(n-1u));
    let smooth_mode=draw.grid_mode.z==2u;
    let c0=smooth_mode ? uint(floor(f)) : min(uint(floor(t*float(n))),n-1u);
    let c1=smooth_mode ? min(c0+1u,n-1u) : c0;
    let w=smooth_mode ? f-floor(f) : 0.0;
    let inset=0.5/max(float2(textureDimensions(flipbook_tex)),float2(1.0));
    let a=flipbook_tex.Sample(flipbook_sampler,cell_uv(c0,grid,i.uv,inset));
    let b=flipbook_tex.Sample(flipbook_sampler,cell_uv(c1,grid,i.uv,inset));
    return particle(i,lerp(a,b,w));
}
[shader("fragment")]
float4 vfx_particle_orb_fs(VfxVertex i):SV_Target0 { return orb(i).color; }
[shader("fragment")]
VfxOutput vfx_particle_orb_reactive_fs(VfxVertex i) {
    let s=orb(i);
    return VfxOutput(s.color,s.reactive);
}
[shader("fragment")]
float4 vfx_particle_image_fs(VfxVertex i):SV_Target0 { return atlas(i).color; }
[shader("fragment")]
VfxOutput vfx_particle_image_reactive_fs(VfxVertex i) {
    let s=atlas(i);
    return VfxOutput(s.color,s.reactive);
}
