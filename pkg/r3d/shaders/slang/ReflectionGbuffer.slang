// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Packing.slang"
#include "Dimensions.slang"
#include "RoundEven.slang"
#include "Pbr.slang"
#include "Anisotropy.slang"
#include "LookupTables.slang"
#include "SpecularLobes.slang"
#include "Luminance.slang"
#include "Octahedral.slang"
#include "Gbuffer.slang"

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

GBufferMaterial gbuffer_material(float4 packed) {
 let coat=packed.z;
 return GBufferMaterial(select(coat>0., packed.w, 0.),packed.x,coat,packed.y);
}

// Loads pixel `p` of the anisotropy target, clamped to its extent so the 1x1
// (0, 0, 0, 1) stand-in bound when no material in the scene has anisotropy or
// a non-unit environment scale reads environment_scale 1 at every pixel.
float4 gbuffer_load_anisotropy(Texture2D<float4> tex,int2 p) {
 let at=clamp(p,int2(0),int2(textureDimensions(tex))-int2(1));
 return tex[at];
}

// The anisotropy `packed` records, its tangent and strength as
// Surface.anisotropy holds them: zero without anisotropy.
float4 gbuffer_anisotropy(float4 packed) {
 if (packed.z<=0.) {
  return float4(0.);
 }
 return float4(octahedral_decode(packed.xy),packed.z);
}

float gbuffer_environment_scale(float4 packed) {
 return packed.w;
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

// The traced lobe of the surface at a pixel: the receiver layer's
// `receiver` under a receiver, else that of the opaque surface the G-buffer
// records.
GBufferTracedLobe gbuffer_surface_lobe(float surface_depth,float opaque_depth,float4 receiver,float4 normals,float4 material,float4 f0) {
 if (gbuffer_under_receiver(surface_depth,opaque_depth)) {
  return gbuffer_receiver_lobe(receiver);
 }
 return gbuffer_traced_lobe(normals,material,f0);
}

// Source completion combines the lit surface's material occlusion with
// the frame's ambient occlusion. Code 0 is reserved for unlit pixels.
static const float GBUFFER_OCCLUSION_STEPS=254.;

bool gbuffer_lit(float4 packed) {
 return packed.a*255.>=.5;
}

float gbuffer_occlusion(float4 packed) {
 return saturate((round_even(packed.a*255.)-1.)/GBUFFER_OCCLUSION_STEPS);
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

float gbuffer_albedo(uint code) {
 if (code==0u) {
  return -1.;
 }
 return float(code-1u)/GBUFFER_ALBEDO_STEPS;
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

// Whether lit colour's alpha `split` names a pixel completion lights.
bool gbuffer_deferred(float split) {
 return split<0.;
}

// A deferred pixel's ambient light (gbuffer_ambient) from its ambient
// texel `response`, its `split` and the resolve's `light`: irradiance / PI
// in rgb and the sky's visibility in alpha.
GBufferAmbient gbuffer_deferred_ambient(float4 response,float split,float4 light) {
 var ambient=gbuffer_ambient(float4(max(response.rgb,float3(0.))*max(light.rgb,float3(0.)),0.),-split);
 ambient.sky_visibility=light.a;
 return ambient;
}
