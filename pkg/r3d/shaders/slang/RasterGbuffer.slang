// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "RoundEven.slang"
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
float4 gbuffer_encode_normals(float3 base,float3 coat) {
 return float4(octahedral_encode(base),octahedral_encode(coat));
}
float3 gbuffer_coat_normal(float4 packed) {
 return octahedral_decode(packed.zw);
}
// The normal of the lobe reflections trace (specular_traced_lobe): the
// coat's on a coated receiver, else the base's.
float3 gbuffer_reflection_normal(float4 packed,float coat) {
 let coated=specular_traced_lobe(coat)==SPECULAR_COAT;
 return octahedral_decode(select(coated, packed.zw, packed.xy));
}
struct GBufferMaterial {
 float coat_roughness;
 float roughness;
 float coat;
 float f90;
};
float4 gbuffer_encode_material(float coat_roughness,float roughness,float coat,float f90) {
 return float4(roughness,f90,coat,coat_roughness);
}
GBufferMaterial gbuffer_material(float4 packed) {
 let coat=packed.z;
 return GBufferMaterial(select(coat>0., packed.w, 0.),packed.x,coat,packed.y);
}
// A surface's anisotropy, its world tangent and strength as Surface.anisotropy
// holds them, and its environment scale. The tangent, a unit vector where
// the strength is above 0, takes two channels, as the normals do, so the
// environment scale has the fourth.
float4 gbuffer_encode_anisotropy(float4 anisotropy,float environment_scale) {
 var tangent=float2(0.);
 if (anisotropy.w>0.) {
  tangent=octahedral_encode(anisotropy.xyz);
 }
 return float4(tangent,anisotropy.w,environment_scale);
}
// The perceptual roughness of the lobe reflections trace
// (specular_traced_lobe): the coat's on a coated receiver, else the base's.
// Unlit receivers reflect nothing: 1, which no method traces.
float gbuffer_traced_roughness(GBufferMaterial material,bool lit) {
 let coated=specular_traced_lobe(material.coat)==SPECULAR_COAT;
 var roughness=select(coated, material.coat_roughness, material.roughness);
 if (!lit) {
  roughness=1.;
 }
 return roughness;
}
// The traced lobe of a surface recorded as `normals`, `material` and `f0`.
GBufferTracedLobe gbuffer_traced_lobe(float4 normals,float4 material,float4 f0) {
 let decoded=gbuffer_material(material);
 return GBufferTracedLobe(gbuffer_reflection_normal(normals,decoded.coat),gbuffer_traced_roughness(decoded,gbuffer_lit(f0)));
}
float4 gbuffer_encode_receiver(GBufferTracedLobe lobe) {
 return float4(octahedral_encode(lobe.normal),lobe.roughness,0.);
}
// Source completion combines the lit surface's material occlusion with
// the frame's ambient occlusion. Code 0 is reserved for unlit pixels.
static const float GBUFFER_OCCLUSION_STEPS=254.;
float4 gbuffer_encode_f0(float3 f0,bool lit,float occlusion) {
 let code=1.+round_even(saturate(occlusion)*GBUFFER_OCCLUSION_STEPS);
 return float4(f0,select(lit, code/255., 0.));
}
bool gbuffer_lit(float4 packed) {
 return packed.a*255.>=.5;
}
float gbuffer_occlusion(float4 packed) {
 return saturate((round_even(packed.a*255.)-1.)/GBUFFER_OCCLUSION_STEPS);
}
// The ambient target's texel for a lit pixel whose ambient light holds the
// diffuse share `diffuse` and the specular multiple scattering `multi`.
float4 gbuffer_encode_ambient(float3 diffuse,float3 multi) {
 return float4(max(diffuse,float3(0.))+max(multi,float3(0.)),0.);
}
// The multiple scattering's share of that ambient light, by luminance: 0
// where it holds none.
float gbuffer_multiscatter_share(float3 diffuse,float3 multi) {
 let total=luminance(max(diffuse,float3(0.))+max(multi,float3(0.)));
 if (total<=0.) {
  return 0.;
 }
 return saturate(luminance(max(multi,float3(0.)))/total);
}
// Lit colour's alpha at a lit pixel, the split of its ambient light and its
// sky visibility: the multiple scattering's share of it in 23rds (24 steps,
// 0..=23), the albedo its occluded diffuse share bounces on (occlusion_albedo)
// in 18ths (20 states: 0 for a negative albedo such as OCCLUSION_NO_BOUNCE, or
// 1..=19 for 0..=18), and the cascades' sky visibility in 63rds (64 steps,
// 0..=63). 24 * 20 * 64 = 30,720 codes fill the finite, normal positive half
// floats 0x0400..=0x7bff exactly, each stored and loaded unchanged without
// subnormals, infinities or NaNs, and untouched by transparent receivers.
static const uint GBUFFER_SPLIT_BASE=0x0400u;
static const uint GBUFFER_SPLIT_MAX=0x7bffu;
static const uint GBUFFER_SHARE_STATES=24u;
static const float GBUFFER_SHARE_STEPS=23.;
static const uint GBUFFER_ALBEDO_STATES=20u;
static const float GBUFFER_ALBEDO_STEPS=18.;
static const float GBUFFER_SKY_STEPS=63.;
uint gbuffer_albedo_code(float albedo) {
 if (albedo<0.) {
  return 0u;
 }
 return 1u+uint(round_even(saturate(albedo)*GBUFFER_ALBEDO_STEPS));
}
float gbuffer_albedo(uint code) {
 if (code==0u) {
  return -1.;
 }
 return float(code-1u)/GBUFFER_ALBEDO_STEPS;
}
float gbuffer_encode_ambient_split(float3 diffuse,float3 multi,float albedo,float sky_visibility) {
 let share=uint(round_even(gbuffer_multiscatter_share(diffuse,multi)*GBUFFER_SHARE_STEPS));
 let albedo_code=gbuffer_albedo_code(albedo);
 let sky=uint(round_even(saturate(sky_visibility)*GBUFFER_SKY_STEPS));
 let code=GBUFFER_SPLIT_BASE+((sky*GBUFFER_ALBEDO_STATES+albedo_code)*GBUFFER_SHARE_STATES+share);
 return unpackHalf2(code).x;
}
struct GBufferAmbientSplit {
 float share;
 float albedo;
 float sky_visibility;
};
GBufferAmbientSplit gbuffer_decode_ambient_split(float split) {
 let code=packHalf2(float2(split,0.))&0x7fffu;
 if (code<GBUFFER_SPLIT_BASE || code>GBUFFER_SPLIT_MAX) {
  return GBufferAmbientSplit(0.,-1.,1.);
 }
 let packed=code-GBUFFER_SPLIT_BASE;
 let share=float(packed%GBUFFER_SHARE_STATES)/GBUFFER_SHARE_STEPS;
 let rest=packed/GBUFFER_SHARE_STATES;
 let albedo_code=rest%GBUFFER_ALBEDO_STATES;
 let albedo=gbuffer_albedo(albedo_code);
 let sky=float(rest/GBUFFER_ALBEDO_STATES)/GBUFFER_SKY_STEPS;
 return GBufferAmbientSplit(share,albedo,sky);
}
// A lit pixel's ambient light from its ambient texel `ambient` and its
// `split` (lit colour's alpha, gbuffer_encode_ambient_split): the diffuse
// share and the multiple scattering, each of the light's colour, exact
// where either is none, the sky visibility, and the albedo the diffuse
// share's occlusion bounces on, negative for none.
struct GBufferAmbient {
 float3 diffuse;
 float3 multi;
 float sky_visibility;
 float albedo;
};
GBufferAmbient gbuffer_ambient(float4 ambient,float split) {
 let decoded=gbuffer_decode_ambient_split(split);
 let light=max(ambient.rgb,float3(0.));
 let multi=light*decoded.share;
 return GBufferAmbient(light-multi,multi,decoded.sky_visibility,decoded.albedo);
}
// Lit colour's alpha at a lit pixel that left its open indirect diffuse
// light to source completion (Shaded.deferred): the split of its
// response (gbuffer_encode_ambient_split) negated, a negative normal half
// float, which no other split is. Its ambient texel holds the response.
float gbuffer_encode_deferred_split(float split) {
 return -split;
}
