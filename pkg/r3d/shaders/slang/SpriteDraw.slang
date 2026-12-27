// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "FogParameters.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "BindUnlit.slang"
#include "SoftFade.slang"
#ifdef SGL_WET
#include "Pbr.slang"
#include "SceneColor.slang"
#include "WaterOptics.slang"
#include "WaterFog.slang"
#else
#include "FrameFog.slang"
#endif
#include "TemporalMasks.slang"
#include "Pbr.slang"
#include "LookupTables.slang"
#include "Octahedral.slang"
#include "Gbuffer.slang"
#include "Sprite.slang"

// Sprite batches (stages/transparent/sprites.rs) under the unlit group 0:
// one instanced draw a batch, six vertices a sprite, each corner placed by
// the view's facing (shading/sprite.wgsl). Unlit: the image's texel, sampled
// as sRGB colour, times the sprite's tint, as three.js r187's
// SpriteMaterial's colour is its map times its colour and opacity
// (ShaderLib/sprite.glsl.js; MIT, stages/post/smaa/LICENSE-three.txt), then
// fogged where it lies.
[[vk::binding(0, 1)]] ConstantBuffer<SpriteBatch> sprite_batch;
[[vk::binding(1, 1)]] StructuredBuffer<SpriteRecord> sprite_records;
[[vk::binding(2, 1)]] Texture2D<float4> sprite_image;
[[vk::binding(3, 1)]] SamplerState sprite_sampler;
[[vk::binding(4, 1)]] StructuredBuffer<SpriteVelocity> sprite_velocities;
[[vk::binding(0, 3)]] DepthTexture2D sprite_depth;
// A blended batch's sprites back to front in this view (group 2).
[[vk::binding(0, 2)]] StructuredBuffer<uint> sprite_order;
// Whether a masked batch's colour marks transparency and composition: its
// sprites or look changed since the last submitted frame.
[[vk::constant_id(0)]] const bool sprite_marks = false;

struct SpriteFragment {
#ifdef SGL_NATIVE_SPIRV
 [[vk::invariant]]
#endif
 precise float4 clip : SV_Position;
 float2 uv : TEXCOORD0;
 float4 tint : TEXCOORD1;
 // Unjittered, this frame and the last submitted frame's (motion).
 float4 current_clip : TEXCOORD2;
 float4 previous_clip : TEXCOORD3;
};
// Sprite `index` of the batch, corner `vertex`.
SpriteFragment sprite_vertex(uint index,uint vertex,float3 velocity) {
 let sprite=sprite_records[index];
 let corner=sprite_quad_corner(vertex);
 let world=float4(sprite_corner(sprite,sprite_batch.axis,sprite_batch.flags,sprite_batch.stretch_seconds,view.view,view.projection,corner,velocity),1.);
 SpriteFragment o = {};
 o.clip=mul(world,view.view_projection);
 o.uv=sprite_uv(sprite,corner);
 o.tint=sprite.tint;
 // Motion: the camera's reprojection of the point the sprite covers this
 // frame, as Godot measures a billboard's (its vertex placed with this
 // frame's facing), exact while the view only translates.
 o.current_clip=mul(world,view.stable_view_projection);
 o.previous_clip=mul(world,view.previous_view_projection);
 return o;
}
// A masked batch's instance i draws sprite i.
[shader("vertex")]
SpriteFragment sprite_vs(uint vertex : SV_VertexID,uint instance : SV_VulkanInstanceID) {
 return sprite_vertex(instance,vertex,float3(0.));
}
// A blended batch's instance i draws the sprite the view's order names.
[shader("vertex")]
SpriteFragment sprite_ordered_vs(uint vertex : SV_VertexID,uint instance : SV_VulkanInstanceID) {
 return sprite_vertex(sprite_order[instance],vertex,float3(0.));
}
[shader("vertex")]
SpriteFragment sprite_velocity_vs(uint vertex : SV_VertexID,uint instance : SV_VulkanInstanceID) {
 return sprite_vertex(instance,vertex,sprite_velocities[instance].velocity);
}
[shader("vertex")]
SpriteFragment sprite_ordered_velocity_vs(uint vertex : SV_VertexID,uint instance : SV_VulkanInstanceID) {
 let index=sprite_order[instance];
 return sprite_vertex(index,vertex,sprite_velocities[index].velocity);
}
float4 sprite_texel(SpriteFragment i) {
 return sprite_image.Sample(sprite_sampler, i.uv)*i.tint;
}
// A masked sprite's texel, its cut-out texels discarded (glTF's alpha
// cutoff).
float3 sprite_masked(SpriteFragment i) {
 let texel=sprite_texel(i);
 if (texel.a<sprite_batch.cutoff) {
  discard;
 }
 return texel.rgb;
}
// A masked batch's depth and motion (Frame item 7), over the opaque depth.
[shader("fragment")]
float4 sprite_depth_fs(SpriteFragment i) : SV_Target0 {
 sprite_masked(i);
 let payload=select((frame.flags&FRAME_HDR_EFFECT_MASK)!=0u, MOTION_MASKED_SPRITE_PAYLOAD, 0u);
 return gbuffer_encode_velocity(i.current_clip,i.previous_clip,payload);
}
// A masked batch's colour (Frame item 9), at the depth its depth pass wrote,
// fogged where it lies.
[shader("fragment")]
float4 sprite_masked_fs(SpriteFragment i) : SV_Target0 {
 return float4(masked_fog(sprite_masked(i),i.clip.xy,fragment_view_depth(view.projection,i.clip)),1.);
}
// A blended sprite, premultiplied as blended surfaces are and fogged where
// it lies.
float4 sprite_blended(SpriteFragment i,float fade) {
 var texel=sprite_texel(i);
 texel.a*=fade;
 return float4(frame_fog_premultiplied(texel.rgb*texel.a,float3(texel.a),i.clip.xy,fragment_view_depth(view.projection,i.clip)),texel.a);
}
[shader("fragment")]
float4 sprite_blended_fs(SpriteFragment i) : SV_Target0 {
 return sprite_blended(i,1.);
}
// An additive sprite: straight colour dimmed by fog transmittance alone
// (as additive glow is, D-44), multiplied by alpha in the blend stage.
float4 sprite_additive(SpriteFragment i,float fade) {
 var texel=sprite_texel(i);
 texel.a*=fade;
 return float4(frame_fog_premultiplied(texel.rgb,float3(0.),i.clip.xy,fragment_view_depth(view.projection,i.clip)),texel.a);
}
[shader("fragment")]
float4 sprite_additive_fs(SpriteFragment i) : SV_Target0 {
 return sprite_additive(i,1.);
}
[shader("fragment")]
void sprite_present_fs(SpriteFragment i) {
 if (sprite_texel(i).a<=0.) {discard;}
}
// The temporal masks (view/targets.rs). A blended sprite marks as a blended
// surface does (geometry.wgsl's blended_masked_fs, after AMD's FSR
// documentation and sample; FidelityFX SDK 1.1.4, MIT, see
// LICENSE-amd-fidelityfx.txt): reactivity and transparency and composition
// by its alpha. A masked sprite has depth and motion of its own; a batch
// that changed since the last submitted frame marks transparency and
// composition 1 where it draws, as AMD's animated textures do
// (framework/rendermodules/animatedtextures/shaders/AnimatedTexture.hlsl),
// and an unchanged one marks nothing.
struct SpriteMasked {
 float4 color : SV_Target0;
 float4 reactive : SV_Target1;
 float composition : SV_Target2;
};
[shader("fragment")]
SpriteMasked sprite_blended_masked_fs(SpriteFragment i) {
 let color=sprite_blended(i,1.);
 return SpriteMasked(color,temporal_reactive(color.a),color.a);
}
[shader("fragment")]
SpriteMasked sprite_additive_masked_fs(SpriteFragment i) {
 let color=sprite_additive(i,1.);
 return SpriteMasked(color,temporal_reactive(color.a),color.a);
}
[shader("fragment")]
SpriteMasked sprite_masked_masked_fs(SpriteFragment i) {
 let color=float4(masked_fog(sprite_masked(i),i.clip.xy,fragment_view_depth(view.projection,i.clip)),1.);
 return SpriteMasked(color,temporal_reactive(0.),select(sprite_marks, 1., 0.));
}
// Where a changed masked batch's sprites stood in the last submitted frame,
// the whole quad, its cut-out texels included (their cell may have changed):
// transparency and composition 1, colour and reactivity kept, so what the
// sprite left is rejected, as a masked material's footprint is marked when
// an edit changes its coverage.
[shader("fragment")]
SpriteMasked sprite_footprint_fs(SpriteFragment i) {
 return SpriteMasked(float4(0.),float4(0.),1.);
}

float sprite_fade(SpriteFragment i) {
 return soft_fade(sprite_depth,i.clip,fragment_view_depth(view.projection,i.clip),sprite_batch.soft_distance);
}
[shader("fragment")]
float4 sprite_soft_blended_fs(SpriteFragment i) : SV_Target0 {
 return sprite_blended(i,sprite_fade(i));
}
[shader("fragment")]
float4 sprite_soft_additive_fs(SpriteFragment i) : SV_Target0 {
 return sprite_additive(i,sprite_fade(i));
}
[shader("fragment")]
SpriteMasked sprite_soft_blended_masked_fs(SpriteFragment i) {
 let color=sprite_blended(i,sprite_fade(i));
 return SpriteMasked(color,temporal_reactive(color.a),color.a);
}
[shader("fragment")]
SpriteMasked sprite_soft_additive_masked_fs(SpriteFragment i) {
 let color=sprite_additive(i,sprite_fade(i));
 return SpriteMasked(color,temporal_reactive(color.a),color.a);
}
