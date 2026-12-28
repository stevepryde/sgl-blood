// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Sentinel negative albedo for surfaces without diffuse multi-bounce (e.g.
// unlit surfaces): occluded diffuse light takes visibility alone.
static const float OCCLUSION_NO_BOUNCE=-1.;
// The one albedo that stands for a surface's diffuse colour `albedo` where
// its ambient diffuse light `diffuse` is occluded after shading (source
// completion, whose G-buffer has one channel for it): the colour's mean by
// that light's luminance, each channel. The multi-bounce is linear in the
// albedo wherever it exceeds the visibility, so the light it lets through
// has the luminance the three channels' own would have; a grey colour, or
// light in one channel, gives the same light exactly. Without light, the
// colour's luminance.
float occlusion_albedo(float3 albedo,float3 diffuse) {
 let light=luminance(max(diffuse,float3(0.)));
 if (light<=0.) {
  return saturate(luminance(albedo));
 }
 return saturate(luminance(albedo*max(diffuse,float3(0.)))/light);
}
float3 occlusion_environment(SpecularLobe lobe,bool coat,float3 probes,float3 sky,float visibility,float sky_visibility,float3 f0,float3 voxel_specular=float3(0.)) {
 return occlusion_environment_bent(lobe,coat,probes,sky,visibility,float4(1.,0.,0.,0.),sky_visibility,f0,voxel_specular);
}
// The share of a direct light that a surface's material occlusion
// `visibility` lets reach a lobe, at cosine `nl` between that lobe's normal
// and the direction it takes the light from: Filament ef1a133's
// computeMicroShadowing (shaders/src/surface_lighting.fs 86-91; Apache-2.0,
// see ../../LICENSE-filament.txt. Modified: translated to Slang via WGSL, full visibility
// returns 1 unevaluated, and visibility below 1 is not clamped to 0.9999,
// so the share tends to 1 as visibility does at every N·L above 0, D-125),
// Chan 2018, "Material Advances in Call of Duty: WWII". A cosine-weighted
// cone of visibility v has cos² of its half-angle 1 − v, so a light
// reaches the surface where N·L exceeds √(1 − v), fading in quadratically
// below that. glTF's occlusion leaves direct light alone; SGL3D departs
// from it as Filament does, for every light (D-66). Below 1, 1 − v in f32
// is at least 2⁻²⁴, so the aperture stays finite.
float occlusion_micro_shadow(float nl,float visibility) {
 if (visibility>=1.) {
  return 1.;
 }
 let aperture=rsqrt(1.-visibility);
 let micro_shadow=saturate(nl*aperture);
 return micro_shadow*micro_shadow;
}
