// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>
#include "Pbr.slang"
// The G-buffer: what the opaque stage records for later stages, and its
// encodings (shading::gbuffer names the target formats).
//
// normal: RG the mapped base normal, BA the coat normal (its clearcoat normal
//  map's, else the geometry normal), both signed [-1, 1] world-space
//  octahedral coordinates.
// material: RG base perceptual roughness and the base lobe's reflectance at
//  grazing incidence (F90, surface_f90) as its environment lights it at the
//  camera's view, beneath its sheen (surface_environment_lobe), in Rg8Unorm
//  (MATERIAL_BASE) while no material in the scene has a clearcoat, and in
//  Rgba8Unorm (MATERIAL_COATED) with coat strength and coat perceptual
//  roughness in BA while one does; when Rg8Unorm is read, B loads 0 and
//  gbuffer_material forces coat_roughness to 0.
// f0: the base lobe's specular reflectance at normal incidence, as F90
//  holds it; in alpha, one 8-bit code:
//  0 where nothing lit was drawn (unlit materials and the clear); on a lit
//  surface, 1 plus its material's occlusion in 254ths (gbuffer_occlusion).
// anisotropy: RG the world anisotropy tangent, signed octahedral as normal
//  holds one (0 without anisotropy), B its strength, A the environment
//  scale, a material value the anisotropy pass of a device that cannot
//  write this target with the others also writes (gbuffer_encode_anisotropy).
//  While no material in the scene has anisotropy or a non-unit environment
//  scale, a 1x1 stand-in holding (0, 0, 0, 1) is bound instead and read
//  clamped through gbuffer_load_anisotropy.
// motion: current minus previous unjittered UV, +y down, at most two screens
//  along its longer axis in RG (gbuffer_encode_motion). B holds previous minus
//  current view depth for perspective projections; A carries depth-motion
//  validity by sign (> 0 valid, <= 0 invalid) and, while FRAME_HDR_EFFECT_MASK
//  is set, an exact binary16 integer payload (0..=255 for the instance's
//  effect_mask, MOTION_MASKED_SPRITE_PAYLOAD = 256 for masked sprites):
//  1 + payload when valid, -payload when invalid (0 when payload is 0).
//  Without an active HDR effect, payload is 0 so A is 1 (valid) or 0 (invalid).
//  Sky writes 0 in B and A. Geometry supplies it from both clip positions.
// ambient: in rgb (Rg11b10Ufloat where renderable, else Rgba16Float), the
//  ambient light within lit colour (Shaded in surface.wgsl) before occlusion,
//  its diffuse share and the specular multiple scattering it carries together;
//  lit colour's alpha holds the multiple scattering's share of it, the albedo
//  its occluded diffuse share bounces on and the cascades' sky visibility a(n)
//  at the pixel, three codes in the 30,720 finite normal positive half floats
//  0x0400..=0x7bff (gbuffer_encode_ambient, gbuffer_encode_ambient_split,
//  gbuffer_decode_ambient_split, gbuffer_ambient), which source completion
//  reads before writing alpha 1 and screen-space composition reads for sky
//  specular occlusion, and completion takes from lit colour what its occlusion
//  hides (occlusion_ambient). Zero where nothing lit was drawn. Where a lit
//  pixel left its open indirect diffuse light to source completion
//  (Shaded.deferred), lit colour's alpha is its split negated
//  (gbuffer_encode_deferred_split) and ambient's rgb holds its response to
//  that light's irradiance / PI in place of the light, unoccluded: completion
//  multiplies the response by the light it samples there, which also holds the
//  sky visibility (gbuffer_deferred_ambient).
// receiver (the Surface contract, specs/sgl3d-architecture.md): where a
//  blended receiver is the surface, RG its traced lobe's normal as `normal`
//  holds one and B that lobe's perceptual roughness. Read only under a
//  receiver, where the surface depth is nearer than the opaque depth.
//
// Its normals and tangents are octahedral (octahedral.wgsl).

float3 gbuffer_base_normal(float4 packed) {
 return octahedral_decode(packed.xy);
}

// The lobe reflections trace: its normal and perceptual roughness.
struct GBufferTracedLobe {
 float3 normal;
 float roughness;
};

// Whether a pixel is under a receiver: its surface depth is nearer than its
// opaque depth (reversed Z).
bool gbuffer_under_receiver(float surface_depth,float opaque_depth) {
 return surface_depth>opaque_depth;
}
GBufferTracedLobe gbuffer_receiver_lobe(float4 receiver) {
 return GBufferTracedLobe(octahedral_decode(receiver.xy),receiver.z);
}

// The motion of a point from its unjittered clip positions in this frame and
// the last submitted one, for geometry and the sky alike, at most
// GBUFFER_MOTION_LIMIT screens along its longer axis with its direction kept.
// Two screens is off-screen for every temporal consumer, even after the
// reflections' 3x3 vicinity search moves the reprojected position a few
// texels, and finite in the half-float target. A previous position on or
// behind the previous camera's plane (w <= 0) has no place on screen: its
// motion is the limit, away from where its clip position points, as a point
// in front tends to as its w reaches zero. Wicked Engine 4323a33
// (WickedEngine/shaders/visibility_velocityCS.hlsl) likewise writes velocity
// only for a positive previous w, clamped to one screen. The current w must
// be positive, as a rasterized fragment's is; callers handle a point the
// current camera cannot place on screen.
static const float GBUFFER_MOTION_LIMIT=2.;
float2 gbuffer_encode_motion(float4 current_clip,float4 previous_clip) {
 let current=current_clip.xy/current_clip.w*float2(0.5,-0.5);
 // The motion times the previous w, finite as w reaches zero; at or behind
 // the plane only the previous position's direction remains.
 let previous_w=max(previous_clip.w,0.);
 let scaled=current*previous_w-previous_clip.xy*float2(0.5,-0.5);
 let longest=max(abs(scaled.x),abs(scaled.y));
 if (previous_w>0. && longest<=GBUFFER_MOTION_LIMIT*previous_w) {
  // Subtract in the same space. Scaling current back up by w can leave
  // a rounding remainder even when both clip positions are identical.
  return current-previous_clip.xy/previous_w*float2(0.5,-0.5);
 }
 // Directly behind the previous camera no direction remains.
 if (longest==0.) {
  return float2(GBUFFER_MOTION_LIMIT,0.);
 }
 return scaled/longest*GBUFFER_MOTION_LIMIT;
}

// NRD's 2.5D motion convention: viewZprev = viewZ + motion.z. For
// SGL's perspective projections clip.w is positive view depth. Both clip
// positions already include instance, skin/morph and shader deformation at
// their frame's time, so this follows moving surfaces as well as the camera.
// XY retains the same bounded, unjittered screen motion. Invalid depth motion
// (behind the old camera or outside finite half storage) rejects AO history.
// A carries validity by sign (> 0 valid, <= 0 invalid) together with an exact
// binary16 integer payload in 0..=256 (0..=255 instance effect_mask, 256
// masked sprite): 1 + payload when valid, -payload when invalid (0 for 0).
// Integers in -256..=257 are exact in IEEE-754 binary16.
static const float GBUFFER_DEPTH_MOTION_LIMIT=65504.;
static const uint MOTION_MASKED_SPRITE_PAYLOAD=256u;
float gbuffer_encode_motion_alpha(bool valid,uint payload) {
 let p=float(min(payload,MOTION_MASKED_SPRITE_PAYLOAD));
 return select(valid, 1.+p, select(payload!=0u, -p, 0.));
}
uint gbuffer_decode_motion_payload(float alpha) {
 return uint(max(round(alpha>0. ? alpha-1. : -alpha),0.));
}

float4 gbuffer_encode_velocity(float4 current_clip,float4 previous_clip,uint payload) {
 let delta=previous_clip.w-current_clip.w;
 let valid=previous_clip.w>0. && abs(delta)<=GBUFFER_DEPTH_MOTION_LIMIT;
 return float4(gbuffer_encode_motion(current_clip,previous_clip),
  select(valid, delta, 0.),gbuffer_encode_motion_alpha(valid,payload));
}
