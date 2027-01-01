// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>

// Store the three affine rows and the eight nontrivial projection coefficients.
// Construct mathematical matrices explicitly, independent of backend storage.
struct VfxMatrices {
    float4 right;
    float4 up;
    float4 back;
    float4 xy;
    float4 zw;
};
float4x4 vfx_matrix(float4 a,float4 b,float4 c,float4 d) {
    let m=float4x4(a,b,c,d);
#if SGL_MATRIX_ROW_MAJOR
    return transpose(m);
#else
    return m;
#endif
}
float4x4 view_matrix(VfxMatrices m) {
    return vfx_matrix(m.right,m.up,m.back,float4(0,0,0,1));
}
float4x4 projection_matrix(VfxMatrices m) {
    let offset=m.xy.zw;
    let ortho=m.zw.z==0.0;
    let z=ortho ? float2(0) : offset;
    let w=ortho ? offset : float2(0);
    return vfx_matrix(float4(m.xy.x,0,z.x,w.x),float4(0,m.xy.y,z.y,w.y),
                      float4(0,0,m.zw.xy),float4(0,0,m.zw.zw));
}
struct VfxVertex {
    float4 clip:SV_Position;
    float2 uv:TEXCOORD0;
    float4 color:TEXCOORD1;
    float3 depth_age_envelope:TEXCOORD2;
};
float envelope(float t,float2 fades) {
    let a=fades.x>0.0 ? smoothstep(0.0,fades.x,t) : 1.0;
    let b=fades.y>0.0 ? smoothstep(0.0,fades.y,1.0-t) : 1.0;
    return a*b;
}
float2 vfx_corner(uint id) {
    return float2(id==1u || id==2u || id==4u ? 1.0 : 0.0,id==2u || id>=4u ? 1.0 : 0.0);
}
struct VfxSample { float4 color; float4 reactive; };
struct VfxOutput { float4 color:SV_Target0; float4 reactive:SV_Target1; };
// FidelityFX reactive union, in units of the 0.9 cap (../../LICENSE-amd-fidelityfx.txt).
float4 vfx_reactive(float share) {
    let r=clamp(share,0.0,0.9);
    return float4(r,0,0,r/0.9);
}
VfxSample composite(VfxVertex i,float4 texel,DepthTexture2D depth,VfxMatrices camera,
                    float fade_distance,float reactive_scale,uint blend) {
    let pixel=clamp(int2(i.clip.xy),int2(0),int2(textureDimensions(depth))-1);
    let z_scene=sgl_linearize_depth_proj(projection_matrix(camera),depth[pixel]);
    let z=i.depth_age_envelope.x;
    var soft=select(z_scene>=z,1.0,0.0);
    if(fade_distance>0.0) {
        let f=saturate((z_scene-z)/fade_distance);
        soft=f*f*(3.0-2.0*f);
    }
    let envelope_a=i.depth_age_envelope.z*soft;
    let a=texel.a*i.color.a*envelope_a;
    if(a<=1e-5) discard;
    let rgb=texel.rgb*i.color.rgb*(blend==1u ? envelope_a : a);
    let share=blend==2u ? dot(rgb,float3(0.2126,0.7152,0.0722)) : a;
    return VfxSample(float4(rgb,blend==2u ? 0.0 : a),vfx_reactive(share*reactive_scale));
}
