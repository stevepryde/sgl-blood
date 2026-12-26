// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Geometric and normal-map specular antialiasing (Kaplanyan 2016; Tokuyoshi
// and Kaplanyan 2019). Ported from Filament ef1a133
// shaders/src/surface_shading_lit.fs normalFiltering with its material
// defaults (variance 0.15, threshold 0.2,
// libs/filamat/include/filamat/MaterialBuilder.h) and desktop
// MIN_PERCEPTUAL_ROUGHNESS (surface_material.fs); Apache-2.0, see
// ../../LICENSE-filament.txt. Modified: translated to Slang via WGSL, derivatives scale of 1,
// split in two: the kernel's roughness, from a lobe's unit normal's screen
// derivatives, taken in uniform control flow per lobe; and a lobe's
// perceptual roughness filtered by it (plus any normal-map Toksvig variance).
// The derivatives' squared lengths are the same in any orthonormal frame, so
// a world-space normal serves as Filament's own. The filtered roughness is
// what the G-buffer holds, as in Filament, HDRP and Unreal.
float pbr_kernel_roughness(float3 normal) {
 let du=ddx(normal);
 let dv=ddy(normal);
 let variance=0.15*(dot(du,du)+dot(dv,dv));
 return min(2.*variance,0.2);
}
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
static const float PBR_TOKSVIG_LENGTH_FLOOR=0.994;
static const float PBR_TOKSVIG_MAX_VARIANCE=0.5;
float pbr_toksvig_variance(float3 raw,float scale) {
 let len=clamp(length(raw),0.01,1.);
 let shortfall=max(PBR_TOKSVIG_LENGTH_FLOOR-len,0.);
 return min(2.*scale*scale*shortfall/len,PBR_TOKSVIG_MAX_VARIANCE);
}
float pbr_filtered_roughness(float rough,float kernel_roughness) {
 let perceptual=clamp(rough,PBR_MIN_PERCEPTUAL_ROUGHNESS,1.);
 let roughness=perceptual*perceptual;
 let square_roughness=saturate(roughness*roughness+kernel_roughness);
 return sqrt(sqrt(square_roughness));
}
// The UV steps of a bump map's forward samples at `uv`: one pixel along
// GLSL's screen axes, whose dFdy is -dpdy on the WebGPU coordinate system
// (three.js r185 BumpMapNode).
float2[2] pbr_bump_steps(float2 uv) {
 return {ddx(uv),-ddy(uv)};
}
// The normal `n` at `world` tilted by a bump map whose heights are `height`
// at the fragment and `forward` one step along each screen axis
// (pbr_bump_steps), scaled by `scale`.
float3 pbr_bump_normal(float3 world,float3 n,float height,float2 forward,float scale,float face) {
 // Three r185 BumpMapNode: normalized positional derivatives and forward
 // texture samples. GLSL dFdy is -dpdy on the WebGPU coordinate system.
 let sx=normalize(ddx(world));
 let sy=normalize(-ddy(world));
 let gradient=(forward-float2(height))*scale;
 let a=cross(sy,n);
 let b=cross(n,sx);
 let determinant=dot(sx,a)*face;
 return normalize(abs(determinant)*n-sign(determinant)*(gradient.x*a+gradient.y*b));
}
// Bevy's D_GGX (146-152): Walter et al. 2007's GGX distribution at alpha
// `roughness`.
float D_GGX(float roughness,float NdotH) {
 let oneMinusNdotHSquared=1.-NdotH*NdotH;
 let a=NdotH*roughness;
 let k=roughness/(oneMinusNdotHSquared+a*a);
 let d=k*k*(1./3.14159265359);
 return d;
}
// Bevy's V_SmithGGXCorrelated (185-191): height-correlated Smith visibility
// at alpha `roughness`. Changed: the denominator is at least 1e-6, as
// three.js's BRDF_GGX keeps it, so a light and view both at the horizon give
// zero, not infinity.
float V_SmithGGXCorrelated(float roughness,float NdotV,float NdotL) {
 let a2=roughness*roughness;
 let lambdaV=NdotL*sqrt((NdotV-a2*NdotV)*NdotV+a2);
 let lambdaL=NdotV*sqrt((NdotL-a2*NdotL)*NdotL+a2);
 let v=0.5/max(lambdaV+lambdaL,.000001);
 return v;
}
// The isotropic GGX lobe of `n`, `v` and `l` at perceptual roughness `r`,
// reflecting `f0` at normal and `f90` at grazing incidence: Bevy's specular
// (405-427) without its multiple scattering, which the caller applies
// (pbr_multiscatter_gain).
float3 pbr_ggx_specular(float3 n,float3 v,float3 l,float r,float3 f0,float f90) {
 return pbr_ggx_lobe(n,v,l,r*r,f0,f90);
}
// The same lobe at the distribution's `alpha`.
float3 pbr_ggx_lobe(float3 n,float3 v,float3 l,float alpha,float3 f0,float f90) {
 let nv=clamp(dot(n,v),0.,1.);
 let nl=clamp(dot(n,l),0.,1.);
 let h=normalize(v+l);
 let nh=clamp(dot(n,h),0.,1.);
 let vh=clamp(dot(v,h),0.,1.);
 return pbr_fresnel_schlick(vh,f0,f90)*D_GGX(alpha,nh)*V_SmithGGXCorrelated(alpha,nv,nl);
}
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
float3 pbr_multiscatter_gain(float3 f0,float2 dfg) {
 let missing=max(1.-dfg.x-dfg.y,0.);
 let average=f0+(float3(1.)-f0)*0.047619;
 return float3(1.)/(float3(1.)-missing*average);
}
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
struct PbrSizedLight {
 float3 direction;
 float intensity;
 // The roughness the lobe is evaluated at toward `direction`.
 float2 alphas;
};
PbrSizedLight pbr_sized_light(float3 direction,float size,float3 reflected,float3 view,float2 alphas) {
 if (size<=0.) {
  return PbrSizedLight(direction,1.,alphas);
 }
 // The lobe's aspect ratio, 1 for an isotropic lobe, whose share of the
 // sphere the representative point takes.
 let k=select(alphas.x>0., alphas.y/alphas.x, 1.);
 let radius=size*k;
 // Bevy's LtFdotR, kept positive (bevyengine/bevy#13318), and the vector
 // from the sphere's centre to the nearest point of the ray.
 let LtFdotR=max(.0001,dot(direction,reflected));
 let centerToRay=LtFdotR*reflected-direction;
 let closestPoint=direction+centerToRay*saturate(radius*rsqrt(max(dot(centerToRay,centerToRay),1e-12)));
 let l=normalize(closestPoint);
 // The light's cone in half-vector space at the representative point, l.h
 // of unit l and view, sqrt((1 + v.l) / 2), with no half vector to
 // normalise. It is 0 only for a light straight behind the view, at
 // grazing, where the Jacobian is unbounded: the floor keeps alpha' finite,
 // and saturate holds it at 1, the widest lobe, there.
 let lh=sqrt(max((1.+dot(view,l))*.5,1e-8));
 let w=size/(2.*sqrt(lh));
 let widened=saturate(alphas+float2(w*(1.-k)));
 let whole=saturate(alphas+float2(w));
 return PbrSizedLight(l,widened.x*widened.y/(whole.x*whole.y),widened);
}
// The environment's single and multiple scattering, the diffuse weight of
// a Lambertian of the base's colour beneath them, and the share of a
// Lambertian's light the dielectric's scattering keeps, whatever its
// colour (the diffuse weight over the base).
struct PbrIblWeights {
 float3 single;
 float3 multi;
 float3 diffuse;
 float3 kept;
};
// Three.js 0.185.1 PhysicalLightingModel.indirect: the dielectric's
// scattering at `dielectric_f0` and the metal's at `metal_f0` (the base,
// or the film's refit of it: computeMultiscattering's Fr), each toward the
// surface's `f90`, mixed by metallic, its multiple scattering the gain's
// share (pbr_multiscatter_gain); the diffuse keeps what the dielectric does
// not scatter. Every source of irradiance a surface takes is weighted by
// diffuse plus multi alike (D-32).
PbrIblWeights pbr_ibl_weights(float3 base,float metallic,float3 dielectric_f0,float3 metal_f0,float f90,float2 dfg) {
 let dielectric_single=pbr_split_sum(dielectric_f0,f90,dfg);
 let dielectric_multi=dielectric_single*(pbr_multiscatter_gain(dielectric_f0,dfg)-float3(1.));
 let metal_single=pbr_split_sum(metal_f0,f90,dfg);
 let metal_multi=metal_single*(pbr_multiscatter_gain(metal_f0,dfg)-float3(1.));
 let kept=(1.-metallic)*(float3(1.)-dielectric_single-dielectric_multi);
 return PbrIblWeights(lerp(dielectric_single,metal_single,metallic),
  lerp(dielectric_multi,metal_multi,metallic),
  base*kept,kept);
}
// KHR_materials_anisotropy's directional roughness
// (acfcbe65e40c53d6d3aa55a7299982bf2c01c75d) at perceptual roughness
// `rough` and strength `strength`: alpha_t = mix(alpha_b, 1, strength²)
// along the axis and alpha_b = roughness² across it, both alpha_b at
// strength 0.
float2 pbr_anisotropic_alphas(float rough,float strength) {
 let ab=rough*rough;
 return float2(lerp(ab,1.,max(strength,0.)*max(strength,0.)),ab);
}
// The base GGX lobe stretched along a KHR_materials_anisotropy axis at
// directional roughness `alphas` (pbr_anisotropic_alphas, or a sized
// light's widening of it, PbrSizedLight.alphas): its distribution and
// height-correlated Smith visibility, as Bevy's D_GGX_anisotropic and
// V_GGX_anisotropic (170-176, 194-208) evaluate them, without KHR's
// illustrative clamp of the visibility to 1 so the lobe meets the
// isotropic one as the strength falls to 0; at strength 0 it is that one,
// at alpha_b. The multiple scattering is the caller's
// (pbr_multiscatter_gain).
float3 pbr_anisotropic_specular(float3 n,float3 v,float3 l,float2 alphas,float3 f0,float f90,float4 axis_strength) {
 if (axis_strength.w<=0.) {
  return pbr_ggx_lobe(n,v,l,alphas.y,f0,f90);
 }
 let t=axis_strength.xyz;
 let b=normalize(cross(n,t));
 let h=normalize(v+l);
 let nv=clamp(dot(n,v),0.,1.);
 let nl=clamp(dot(n,l),0.,1.);
 let at=alphas.x;
 let ab=alphas.y;
 let f=float3(ab*dot(t,h),at*dot(b,h),at*ab*clamp(dot(n,h),0.,1.));
 let w2=at*ab/dot(f,f);
 let distribution=at*ab*w2*w2/3.14159265359;
 let gv=nl*length(float3(at*dot(t,v),ab*dot(b,v),nv));
 let gl=nv*length(float3(at*dot(t,l),ab*dot(b,l),nl));
 return pbr_fresnel_schlick(clamp(dot(v,h),0.,1.),f0,f90)*distribution*(0.5/max(gv+gl,.000001));
}
