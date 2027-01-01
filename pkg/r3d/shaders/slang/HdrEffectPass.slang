// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include <sgl/fullscreen.slang>
#include "FullscreenVs.slang"
#include <sgl/color_space.slang>
#include <sgl/color_space.slang>
#include "Gbuffer.slang"
#include "EffectContext.slang"
#include "Game.slang"

// HdrEffectFrameUniform packs unjittered camera matrices, the resolved
// scene's pixel size and the primary light shared with the material pass.
struct HdrEffectFrame {
 float4x4 projection;
 float4x4 view_from_clip;
 float4x4 world_from_view;
 float3 eye;
 float time;
 float2 size;
 float phase;
 PrimarySun primary_sun;
};
[[vk::binding(0, 0)]] ConstantBuffer<HdrEffectFrame> effect_frame;
[[vk::binding(1, 0)]] ConstantBuffer<EffectParams> effect_params;
[[vk::binding(2, 0)]] Texture2D<float4> effect_scene;
[[vk::binding(3, 0)]] DepthTexture2D effect_depth;
[[vk::binding(4, 0)]] Texture2D<float4> effect_exposure;
[[vk::binding(5, 0)]] SamplerState effect_sampler;
[[vk::binding(6, 0)]] Texture2D<float4> effect_opaque_normal;
[[vk::binding(7, 0)]] DepthTexture2D effect_opaque_depth;
[[vk::binding(8, 0)]] Texture2D<float4> effect_receiver_normal;
[[vk::binding(9, 0)]] Texture2D<float4> effect_motion;

float3 effect_color(float2 uv) {
 let sampled=effect_scene.SampleLevel(effect_sampler,uv,0.);
 return finite_filtered(effect_scene,sampled,uv,int2(0)).rgb;
}
// Under upscaling the geometry targets have a different resolution than
// the antialiased scene. Always read the same unfiltered geometry texel.
int2 effect_render_texel(float2 uv) {
 let size=textureDimensions(effect_depth);
 return clamp(int2(floor(uv*float2(size))),int2(0),int2(size)-1);
}
float effect_view_depth(float2 uv) {
 let ndc=float2(uv.x*2.-1.,1.-uv.y*2.);
 let slope=view_oblique_depth(effect_frame.projection,ndc);
 return projected_view_depth(effect_frame.projection,effect_depth[effect_render_texel(uv)],slope);
}
// Two points on the ray work under both perspective and orthographic
// projection. Reversed-Z maps the near plane to one.
float3 effect_view_ray(float2 uv) {
 let ndc=float2(uv.x*2.-1.,1.-uv.y*2.);
 let first=mul(float4(ndc,1.,1.),effect_frame.view_from_clip);
 let second=mul(float4(ndc,.5,1.),effect_frame.view_from_clip);
 let ray=normalize(second.xyz/second.w-first.xyz/first.w);
 return ray.z>0. ? -ray : ray;
}
float effect_along(float depth,float3 ray) {
 if (depth>=SCENE_DEPTH_FAR) {return SCENE_DEPTH_FAR;}
 return min(depth/max(-ray.z,1e-6),SCENE_DEPTH_FAR);
}
float effect_distance(float2 uv) {
 return effect_along(effect_view_depth(uv),effect_view_ray(uv));
}
float3 effect_normal(float2 uv) {
 let texel=effect_render_texel(uv);
 let surface_depth=effect_depth[texel];
 if (surface_depth<=0.) {return float3(0.);}
 let payload=gbuffer_decode_motion_payload(effect_motion[texel].a);
 if (payload==MOTION_MASKED_SPRITE_PAYLOAD) {return float3(0.);}
 if (gbuffer_under_receiver(surface_depth,effect_opaque_depth[texel])) {
  return gbuffer_receiver_lobe(effect_receiver_normal[texel]).normal;
 }
 return gbuffer_base_normal(effect_opaque_normal[texel]);
}
uint effect_mask(float2 uv) {
 let texel=effect_render_texel(uv);
 if (effect_depth[texel]<=0.) {return 0u;}
 let payload=gbuffer_decode_motion_payload(effect_motion[texel].a);
 return payload>=MOTION_MASKED_SPRITE_PAYLOAD ? 0u : payload;
}

[shader("fragment")]
float4 hdr_effect_fs(float4 position : SV_Position) : SV_Target0 {
 let texel=finite_scene_color(effect_scene[int2(position.xy)]);
 let uv=position.xy/effect_frame.size;
 let ray=effect_view_ray(uv);
 let depth=effect_view_depth(uv);
 let ctx=EffectContext(uv,position.xy,effect_frame.size,depth,effect_along(depth,ray),
     normalize(mul(float4(ray,0.),effect_frame.world_from_view).xyz),effect_exposure[int2(0)].r,
     effect_frame.eye,effect_frame.time,effect_frame.phase,
     effect_frame.primary_sun.sun_dir,effect_frame.primary_sun.sun_color);
 return float4(game_radiance(hdr_effect(texel.rgb,ctx,effect_params)),texel.a);
}
