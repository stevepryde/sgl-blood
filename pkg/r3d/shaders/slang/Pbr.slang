// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// SGL3D's BRDF, by the references D-32 names (specs/decisions.md): glTF 2.0
// and its KHR extensions for what a material's values mean, Filament's
// shading maths and energy treatment as Bevy's WGSL ports them, three.js
// r185 for what Filament lacks. GGX with height-correlated Smith visibility
// and Schlick's Fresnel; perceptual roughness is squared once to give the
// distribution's alpha. Bevy 9d12036 crates/bevy_pbr/src/render/
// pbr_lighting.wesl, MIT OR Apache-2.0 (LICENSE-bevy.txt); Filament ef1a133
// shaders/src, Apache-2.0 (LICENSE-filament.txt); three.js r185
// src/nodes/functions, MIT (stages/post/smaa/LICENSE-three.txt). Modified:
// translated to WGSL.
// The least perceptual roughness a surface shades at: Filament's desktop
// MIN_PERCEPTUAL_ROUGHNESS (surface_material.fs), at raster fragments and ray
// hits alike.

// Geometric and normal-map specular antialiasing (Kaplanyan 2016; Tokuyoshi
// and Kaplanyan 2019). Ported from Filament ef1a133
// shaders/src/surface_shading_lit.fs normalFiltering with its material
// defaults (variance 0.15, threshold 0.2,
// libs/filamat/include/filamat/MaterialBuilder.h) and desktop
// MIN_PERCEPTUAL_ROUGHNESS (surface_material.fs); Apache-2.0, see
// LICENSE-filament.txt. Modified: translated to WGSL, derivatives scale of 1,
// split in two: the kernel's roughness, from a lobe's unit normal's screen
// derivatives, taken in uniform control flow per lobe; and a lobe's
// perceptual roughness filtered by it (plus any normal-map Toksvig variance).
// The derivatives' squared lengths are the same in any orthonormal frame, so
// a world-space normal serves as Filament's own. The filtered roughness is
// what the G-buffer holds, as in Filament, HDRP and Unreal.

// Normal-map specular antialiasing from mipmap length shortening (Toksvig
// 2005, "Mipmapping Normal Maps"; Chan 2018, "Material Advances in Call of
// Duty: WWII"; Walter et al. 2007's s = 2 / alpha²): an unnormalised
// tangent-space normal `raw` (texel * 2 - 1, measured before normal_scale)
// whose linearly box-averaged mip length L falls below 1 carries sub-texel
// normal variance 2 * scale² * (1 - L) / L added to GGX alpha². Measuring L
// before scaling xy by `scale` ensures a flat or constant normal map with
// scale != 1 adds zero variance. The 0.994 length floor absorbs worst-case
// 8-bit UNORM unit-normal quantization (min L = 0.99403 over the hemisphere)
// so un-minified smooth 8-bit normal maps do not stipple. Capped at 0.5
// (alpha <= 0.707, perceptual roughness <= 0.841).

// The UV steps of a bump map's forward samples at `uv`: one pixel along
// GLSL's screen axes, whose dFdy is -dpdy on the WebGPU coordinate system
// (three.js r185 BumpMapNode).

// Schlick's Fresnel at cosine `c` from `f0` at normal incidence toward `f90`
// at grazing: Bevy's F_Schlick_vec (306-309), as Filament's F_Schlick
// (surface_brdf.fs) and the Khronos glTF Sample Renderer's F_Schlick
// (0686eb2 source/Renderer/shaders/brdf.glsl 30-36, whose multiplications
// this takes in place of pow) evaluate it; the DFG table integrates it.
float3 pbr_fresnel_schlick(float c,float3 f0,float f90) {
 let x=clamp(1.-c,0.,1.);
 let x2=x*x;
 return f0+(float3(f90)-f0)*(x2*x2*x);
}
// The unit view vector of a surface at `world`, the direction toward the
// viewer whose eye is `eye` and whose backward axis, its view's +Z in world
// space, is `backward`: toward the eye under a `perspective` projection;
// under an orthographic one every view ray runs along the axis, so the axis
// itself, wherever the surface lies, before the eye included. Filament
// ef1a133's shading_view (shaders/src/surface_shading_parameters.fs 37–42),
// Bevy 9d12036's calculate_view (crates/bevy_pbr/src/render/
// pbr_functions.wesl 251–264).

// A coat's Fresnel toward the view, weighted by the coat: Schlick's
// (pbr_fresnel_schlick) at the coat normal's cosine to the view, with F0
// 0.04 and F90 1, the cosine at which Three.js 0.185.1's
// PhysicalLightingModel.finish takes it. Callers dim the light beneath the
// coat by it.

// Bevy's D_GGX (146-152): Walter et al. 2007's GGX distribution at alpha
// `roughness`.

// Bevy's V_SmithGGXCorrelated (185-191): height-correlated Smith visibility
// at alpha `roughness`. Changed: the denominator is at least 1e-6, as
// three.js's BRDF_GGX keeps it, so a light and view both at the horizon give
// zero, not infinity.

// The isotropic GGX lobe of `n`, `v` and `l` at perceptual roughness `r`,
// reflecting `f0` at normal and `f90` at grazing incidence: Bevy's specular
// (405-427) without its multiple scattering, which the caller applies
// (pbr_multiscatter_gain).

// The split sum's single scattering from the DFG table's scale and bias
// `dfg`, toward `f90` at grazing: Bevy's EnvBRDFApprox (542-544), three.js's
// EnvironmentBRDF.

// The gain that restores the energy a GGX lobe's single scattering loses to
// multiple scattering, from its DFG lookup `dfg` at the view: Fdez-Agüera
// 2019 ("A Multiple-Scattering Microfacet Model for Real-Time Image Based
// Lighting", JCGT 8(1)), F_ss E_ss + F_ms E_ms = F_ss E_ss / (1 - F_avg
// E_ms), as three.js's computeMultiscattering (PhysicalLightingModel.js
// 570-590) and Khronos's getIBLGGXFresnel (ibl.glsl 26-43) apply it to the
// environment. Every lobe that scatters takes it, under direct light too,
// where Filament and Bevy scale the lobe by 1 + F0 (1/E - 1)
// (surface_shading_lit.fs 268; specular_multiscatter, 331-344): the two
// agree on a white metal, and this keeps direct and environment light alike
// on coloured metals (D-32).
// The energy single scattering misses is never below 0: the table's Monte
// Carlo noise puts its sum a hair above 1 on the smoothest lobes, which
// would take light from them.

// A sized light as a specular lobe of distribution roughness `alphas`
// (along its tangent and its bitangent, equal for an isotropic lobe; see
// pbr_anisotropic_alphas) sees it, seen along `view`, toward unit
// `direction` from a sphere of radius `size` at unit distance (a point or
// spot light's radius over its distance, a directional light's disc
// radius): Karis's representative point (2013, "Real Shading in Unreal
// Engine 4", 14-16, eq. 11), the point of the sphere nearest the lobe's
// mirror ray `reflected`, as Bevy's
// compute_specular_layer_values_for_point_light finds it (361-401), and his
// normalisation (alpha / alpha')² (eq. 14) of the distribution widened by
// the light's cone (eq. 10). Changed: the cone is taken into half-vector
// space by its Jacobian, dw_h = dw_l / (4 l.h) (Walter et al. 2007, eq. 14),
// a cone of radius size / (2 sqrt(l.h)) where Karis's eq. 10 takes its
// normal-incidence value size / 2; Bevy's specular_fix_remap and
// solid-angle factor are not taken; and the directional light's disc is a
// sphere at unit distance. An anisotropic lobe, which no single point of
// the sphere stands for, takes the representative point of a sphere
// shrunk by its aspect ratio k = alpha_b / alpha_t and the rest of the cone
// as widening of both its roughnesses, a lobe of roughness
// alpha + w (1 - k) normalised by the widened areas' ratio
// (alpha_t1 alpha_b1) / (alpha_t' alpha_b'), which at k = 1 is Karis's
// whole and as k falls to 0 the lobe widened about the light's centre.
// D-32 and D-130 (specs/decisions.md) record the measurements behind each.
// A size of 0 is the light's own direction, whole.

// Beer-Lambert's transmittance over `transmissionDistance` metres of a
// volume whose attenuation coefficient per metre is `attenuation`: 1 where
// the attenuation distance is infinite, whose coefficient is 0. three.js r185's
// volumeAttenuation (2431a09f src/nodes/functions/PhysicalLightingModel.js;
// MIT, stages/post/smaa/LICENSE-three.txt), which the refracted lobe
// (transmission.wgsl) and the diffusely transmitted one (surface.wgsl) take.
float3 volumeAttenuation(float transmissionDistance,float3 attenuation) {
 return exp(-attenuation*transmissionDistance);
}
// The environment's single and multiple scattering, the diffuse weight of
// a Lambertian of the base's colour beneath them, and the share of a
// Lambertian's light the dielectric's scattering keeps, whatever its
// colour (the diffuse weight over the base).

float3 pbr_hemisphere(float3 n,float3 upper,float3 ground,float intensity) {
 return lerp(ground,upper,n.y*.5+.5)*intensity;
}

// Three.js 0.185.1 PhysicalLightingModel.indirect: the dielectric's
// scattering at `dielectric_f0` and the metal's at `metal_f0` (the base,
// or the film's refit of it: computeMultiscattering's Fr), each toward the
// surface's `f90`, mixed by metallic, its multiple scattering the gain's
// share (pbr_multiscatter_gain); the diffuse keeps what the dielectric does
// not scatter. Every source of irradiance a surface takes is weighted by
// diffuse plus multi alike (D-32).

// KHR_materials_anisotropy's directional roughness
// (acfcbe65e40c53d6d3aa55a7299982bf2c01c75d) at perceptual roughness
// `rough` and strength `strength`: alpha_t = mix(alpha_b, 1, strength²)
// along the axis and alpha_b = roughness² across it, both alpha_b at
// strength 0.

// The base GGX lobe stretched along a KHR_materials_anisotropy axis at
// directional roughness `alphas` (pbr_anisotropic_alphas, or a sized
// light's widening of it, PbrSizedLight.alphas): its distribution and
// height-correlated Smith visibility, as Bevy's D_GGX_anisotropic and
// V_GGX_anisotropic (170-176, 194-208) evaluate them, without KHR's
// illustrative clamp of the visibility to 1 so the lobe meets the
// isotropic one as the strength falls to 0; at strength 0 it is that one,
// at alpha_b. The multiple scattering is the caller's
// (pbr_multiscatter_gain).

// The reciprocal of the record's IOR `ior` (at least 1, or 0), which
// refraction takes: 0 for an infinite one (KHR_materials_ior's 0), whose
// rays leave along -n. The max keeps the branch select does not take finite.
float transmission_eta(float ior) {
 return select(ior==0., 0., 1./max(ior,1.));
}

static const float PBR_MIN_PERCEPTUAL_ROUGHNESS=.045;

float3 pbr_view(float3 world,float3 eye,float3 backward,bool perspective) {
 if (perspective) {
  return normalize(eye-world);
 }
 return normalize(backward);
}

float pbr_coat_fresnel(float3 coat_normal,float3 view,float coat) {
 let coat_view_cosine=clamp(dot(coat_normal,view),0.,1.);
 return coat*pbr_fresnel_schlick(coat_view_cosine,float3(.04),1.).x;
}

float3 pbr_split_sum(float3 f0,float f90,float2 dfg) {
 return f0*dfg.x+float3(f90*dfg.y);
}
