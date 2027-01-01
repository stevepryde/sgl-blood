// SPDX-License-Identifier: MIT OR Apache-2.0
#include <sgl/brdf.slang>
#include <sgl/stylized.slang>
#include <sgl/specular_aa.slang>
#include <sgl/shadows_sample.slang>
#include <sgl/atmosphere_sample.slang>
#include <sgl/packing.slang>

struct Matrices { float4x4 proj; float4x4 vp; float4x4 inverse_vp; };
[[vk::binding(0,0)]] ConstantBuffer<Matrices> camera;
[[vk::binding(1,0)]] RWStructuredBuffer<float4> results;

[shader("compute")]
[numthreads(8,8,1)]
void library_math(uint3 id : SV_DispatchThreadID) {
    uint i = id.y*32+id.x;
    float2 dfg = sgl_dfg_approx(float(id.x)/31, float(id.y)/31);
    float3 white = sgl_split_sum(float3(1),1,dfg)*sgl_multiscatter_gain(float3(1),dfg);
    results[i] = float4(dfg,white.r,max(abs(white.g-1),abs(white.b-1)));
    if (i < 256) {
        float u = (float(i)+0.5)/128-1;
        results[1024+i] = float4(sgl_wrap_ndl(u,0),sgl_wrap_ndl(u,0.5),sgl_wrap_ndl(u,1),white.b);
    }
    if (i < 7) {
        float3 n = i == 6 ? normalize(float3(1)) : float3(i<2,i>=2 && i<4,i>=4)*(i%2==0 ? 1.0 : -1.0);
        float3 w = sgl_triplanar_weights(n);
        float3 f = float3(0,0,1);
        results[1280+i] = float4(sgl_triplanar_blend_udn(n,f,f,f,w),1);
        results[1287+i] = float4(sgl_triplanar_blend_whiteout(n,f,f,f,w),1);
        if (i < 2) {
            float3 t = float3(0.4,0.3,0.866);
            results[1294+i] = float4(sgl_triplanar_blend_udn(n,t,t,t,w,1),1);
        }
    }
    if (i != 0) return;
    float3 pos = float3(1,2,0);
    float4 clip = sgl_mul_mat4(camera.vp,float4(pos,1));
    float3 ndc = clip.xyz/clip.w;
    results[1296] = float4(sgl_reconstruct_world_pos(sgl_ndc_to_uv(ndc.xy),ndc.z,camera.inverse_vp),
                            sgl_linearize_depth_proj(camera.proj,ndc.z));
    results[1297] = float4(sgl_compute_velocity_uv(pos,float3(0,1,0),camera.vp,camera.vp),
                           sgl_encode_motion_clip(clip,clip));
    results[1298] = sgl_shadow_cascade_uvz(camera.vp,pos);
    results[1299] = float4(sgl_dfg_approx(1,0.045),sgl_dfg_approx(0,0.045));
    results[1300] = float4(sgl_dfg_approx(0.5,0.5),sgl_fast_atan2(0,0),sgl_toksvig_variance(float3(0,0,0.8),1));
    float3 up = float3(0,1,0);
    results[1301] = float4(sgl_ggx_lobe(up,up,-up,0.5,float3(0.04),1),1);
    results[1302] = float4(sgl_sky_view_r_mu_azimuth_to_uv(SGL_EARTH_GROUND_RADIUS-1,1,0),
                           sgl_encode_motion_clip(clip,float4(1,2,1,-2)));
    results[1303] = float4(sgl_encode_motion_clip(clip,float4(2,1,1,0)),0,0);
    results[1304] = sgl_exponential_height_fog(float3(0),float3(1,0,0),1,1,1,0,0,float3(1));
    results[1305] = sgl_exponential_height_fog(float3(0),up,200,1,1,0,0,float3(1));
    results[1306] = sgl_exponential_height_fog(up*200,-up,200,1,1,0,0,float3(1));
    results[1307] = sgl_exponential_height_fog(float3(0),up,1e30,1,1,0,0,float3(1));
    float3 tint = float3(0.1,0.3,0.8);
    results[1308] = float4(sgl_shadow_tint(float3(0),tint,0,0),1);
    results[1309] = float4(sgl_shadow_tint(float3(1),tint,0,0),1);
    results[1310] = float4(sgl_shadow_tint(float3(0.9,0.2,0.1),tint,0,0),1);
    results[1311] = float4(sgl_foliage_translucency(up,-up,up,float3(1),0,1,2,0),1);
    // Use the projection's vertical axis so the degenerate cases execute on the GPU.
    float3 n = float3(0,sign(camera.proj[1][1]),0);
    results[1312] = sgl_exponential_height_fog(n*100,-n,200,0.01,1,0,0,float3(1));
    float2 alphas = float2(0.5,0.25);
    float3 v = float3(sqrt(0.96),-0.2,0);
    float3 l = float3(-v.x,v.y,0);
    float3 back = sgl_anisotropic_specular(n,v,l,alphas,float3(0.04),1,float4(1,0,0,1));
    results[1313] = float4(back,back.r*saturate(dot(n,l)));
    results[1314] = float4(sgl_anisotropic_specular(n,n,n,alphas,float3(0.04),1,float4(n,1)),1);
}
