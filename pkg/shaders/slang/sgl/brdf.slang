// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/specular_aa.slang>
// Bevy 9d12036 and Filament GGX, Three.js multiscattering and volume.
// ../../LICENSE-bevy.txt, ../../LICENSE-filament.txt, ../../LICENSE-three.txt
static const float SGL_PI = 3.141592653589793;
static const float SGL_INV_PI = 0.3183098861837907;
static const float SGL_DIELECTRIC_F0 = 0.04;
float3 sgl_fresnel_schlick(float cos_theta,float3 f0,float f90 = 1.0) {
    let x = saturate(1.0-cos_theta);
    let x2 = x*x;
    return f0+(float3(f90)-f0)*(x2*x2*x);
}
float3 sgl_half_vector(float3 n,float3 v,float3 l) {
    let hv_raw = v+l;
    let hv_len2 = dot(hv_raw,hv_raw);
    return select(hv_len2 > 1e-12, hv_raw * rsqrt(max(hv_len2,1e-12)), n);
}
float3 sgl_split_sum(float3 f0,float f90,float2 dfg) { return f0*dfg.x+float3(f90*dfg.y); }
float3 sgl_multiscatter_gain(float3 f0,float2 dfg) {
    let missing = max(1.0-dfg.x-dfg.y,0.0);
    let average = f0+(1.0-f0)*(1.0/21.0);
    return 1.0/max(1.0-missing*average,float3(1e-4));
}
float2 sgl_dfg_approx(float n_dot_v, float perceptual_roughness) {
    let nv = saturate(n_dot_v);
    let r = clamp(perceptual_roughness, SGL_MIN_PERCEPTUAL_ROUGHNESS, 1.0);
    let c0 = float4(-1.0, -0.0275, -0.572, 0.022);
    let c1 = float4(1.0, 0.0425, 1.04, -0.04);
    let q = r * c0 + c1;
    let a004 = min(q.x * q.x, exp2(-9.28 * nv)) * q.x + q.y;
    let ab = float2(-1.04, 1.04) * a004 + q.zw;
    let scale = saturate(ab.x);
    let bias = clamp(ab.y, 0.0, 1.0 - scale);
    return float2(scale, bias);
}
float sgl_d_ggx(float roughness,float NdotH) {
 let oneMinusNdotHSquared=1.-NdotH*NdotH;
 let a=NdotH*roughness;
 let k=roughness/max(oneMinusNdotHSquared+a*a,1e-12);
 let d=k*k*(1./3.14159265359);
 return d;
}
// Bevy's sgl_v_smith_ggx_correlated (185-191): height-correlated Smith visibility
// at alpha `roughness`. Changed: the denominator is at least 1e-6, as
// three.js's BRDF_GGX keeps it, so a light and view both at the horizon give
// zero, not infinity.
float sgl_v_smith_ggx_correlated(float roughness,float NdotV,float NdotL) {
 let a2=roughness*roughness;
 let lambdaV=NdotL*sqrt((NdotV-a2*NdotV)*NdotV+a2);
 let lambdaL=NdotV*sqrt((NdotL-a2*NdotL)*NdotL+a2);
 let v=0.5/max(lambdaV+lambdaL,.000001);
 return v;
}
// The isotropic GGX lobe of `n`, `v` and `l` at perceptual roughness `r`,
// reflecting `f0` at normal and `f90` at grazing incidence: Bevy's specular
// (405-427) without its multiple scattering, which the caller applies
// (sgl_multiscatter_gain).
float3 sgl_ggx_specular(float3 n,float3 v,float3 l,float r,float3 f0,float f90) {
 return sgl_ggx_lobe(n,v,l,r*r,f0,f90);
}
// The same lobe at the distribution's `alpha`.
float3 sgl_ggx_lobe(float3 n,float3 v,float3 l,float alpha,float3 f0,float f90) {
 let nv=clamp(dot(n,v),0.,1.);
 let nl=clamp(dot(n,l),0.,1.);
 let h=sgl_half_vector(n,v,l);
 let nh=clamp(dot(n,h),0.,1.);
 let vh=clamp(dot(v,h),0.,1.);
 return sgl_fresnel_schlick(vh,f0,f90)*sgl_d_ggx(alpha,nh)*sgl_v_smith_ggx_correlated(alpha,nv,nl);
}
struct SglSizedLight {
 float3 direction;
 float intensity;
 // The roughness the lobe is evaluated at toward `direction`.
 float2 alphas;
};
SglSizedLight sgl_sized_light(float3 direction,float size,float3 reflected,float3 view,float2 alphas) {
 if (size<=0.) {
  return SglSizedLight(direction,1.,alphas);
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
 return SglSizedLight(l,widened.x*widened.y/(whole.x*whole.y),widened);
}
// The environment's single and multiple scattering, the diffuse weight of
// a Lambertian of the base's colour beneath them, and the share of a
// Lambertian's light the dielectric's scattering keeps, whatever its
// colour (the diffuse weight over the base).
struct SglIblWeights {
 float3 single;
 float3 multi;
 float3 diffuse;
 float3 kept;
};
// Three.js 0.185.1 PhysicalLightingModel.indirect: the dielectric's
// scattering at `dielectric_f0` and the metal's at `metal_f0` (the base,
// or the film's refit of it: computeMultiscattering's Fr), each toward the
// surface's `f90`, mixed by metallic, its multiple scattering the gain's
// share (sgl_multiscatter_gain); the diffuse keeps what the dielectric does
// not scatter. Every source of irradiance a surface takes is weighted by
// diffuse plus multi alike (D-32).
SglIblWeights sgl_ibl_weights(float3 base,float metallic,float3 dielectric_f0,float3 metal_f0,float f90,float2 dfg) {
 let dielectric_single=sgl_split_sum(dielectric_f0,f90,dfg);
 let dielectric_multi=dielectric_single*(sgl_multiscatter_gain(dielectric_f0,dfg)-float3(1.));
 let metal_single=sgl_split_sum(metal_f0,f90,dfg);
 let metal_multi=metal_single*(sgl_multiscatter_gain(metal_f0,dfg)-float3(1.));
 let kept=(1.-metallic)*(float3(1.)-dielectric_single-dielectric_multi);
 return SglIblWeights(lerp(dielectric_single,metal_single,metallic),
  lerp(dielectric_multi,metal_multi,metallic),
  base*kept,kept);
}
// KHR_materials_anisotropy's directional roughness
// (acfcbe65e40c53d6d3aa55a7299982bf2c01c75d) at perceptual roughness
// `rough` and strength `strength`: alpha_t = mix(alpha_b, 1, strength²)
// along the axis and alpha_b = roughness² across it, both alpha_b at
// strength 0.
float2 sgl_anisotropic_alphas(float rough,float strength) {
 let ab=rough*rough;
 return float2(lerp(ab,1.,max(strength,0.)*max(strength,0.)),ab);
}
// The base GGX lobe stretched along a KHR_materials_anisotropy axis at
// directional roughness `alphas` (sgl_anisotropic_alphas, or a sized
// light's widening of it, SglSizedLight.alphas): its distribution and
// height-correlated Smith visibility, as Bevy's sgl_d_ggx_anisotropic and
// V_GGX_anisotropic (170-176, 194-208) evaluate them, without KHR's
// illustrative clamp of the visibility to 1 so the lobe meets the
// isotropic one as the strength falls to 0; at strength 0 it is that one,
// at alpha_b. The multiple scattering is the caller's
// (sgl_multiscatter_gain).
float3 sgl_anisotropic_specular(float3 n,float3 v,float3 l,float2 alphas,float3 f0,float f90,float4 axis_strength) {
 if (axis_strength.w<=0.) {
  return sgl_ggx_lobe(n,v,l,alphas.y,f0,f90);
 }
 let t=axis_strength.xyz;
 let bc=cross(n,t);
 let bc2=dot(bc,bc);
 if (bc2<=1e-12) return sgl_ggx_lobe(n,v,l,alphas.y,f0,f90);
 let b=bc*rsqrt(bc2);
 let h=sgl_half_vector(n,v,l);
 let nv=clamp(dot(n,v),0.,1.);
 let nl=clamp(dot(n,l),0.,1.);
 let at=alphas.x;
 let ab=alphas.y;
 let f=float3(ab*dot(t,h),at*dot(b,h),at*ab*clamp(dot(n,h),0.,1.));
 let w2=at*ab/max(dot(f,f),1e-12);
 let distribution=at*ab*w2*w2/3.14159265359;
 let gv=nl*length(float3(at*dot(t,v),ab*dot(b,v),nv));
 let gl=nv*length(float3(at*dot(t,l),ab*dot(b,l),nl));
 return sgl_fresnel_schlick(clamp(dot(v,h),0.,1.),f0,f90)*distribution*(0.5/max(gv+gl,.000001));
}
float3 sgl_diffuse_lambert(float3 diffuse_color) { return diffuse_color*SGL_INV_PI; }
float3 sgl_diffuse_burley(float3 diffuse_color,float perceptual_roughness,float n_dot_v,float n_dot_l,float l_dot_h) {
    let fd90 = 0.5+2.0*perceptual_roughness*l_dot_h*l_dot_h;
    return sgl_diffuse_lambert(diffuse_color)*sgl_fresnel_schlick(n_dot_l,float3(1),fd90).x*sgl_fresnel_schlick(n_dot_v,float3(1),fd90).x;
}
float sgl_clearcoat_fresnel(float3 coat_normal,float3 view,float coat_strength) {
    return coat_strength*sgl_fresnel_schlick(saturate(dot(coat_normal,view)),float3(SGL_DIELECTRIC_F0)).x;
}
float sgl_clearcoat_lobe(float3 n,float3 v,float3 l,float roughness,float strength,out float out_fresnel_lh) {
    out_fresnel_lh = sgl_clearcoat_fresnel(sgl_half_vector(n,v,l),v,strength);
    return strength*sgl_ggx_specular(n,v,l,roughness,float3(SGL_DIELECTRIC_F0),1.0).x;
}
// Integrates to pi on the full sphere, including the back-lit band.
float sgl_wrap_ndl(float n_dot_l,float wrap) {
    let w = saturate(wrap);
    return max(0.0,n_dot_l+w)/((1.0+w)*(1.0+w));
}
float3 sgl_subsurface_wrap(float3 albedo,float3 subsurface_tint,float n_dot_l,float wrap,float scatter_width) {
    let f = smoothstep(0.0,max(scatter_width,1e-6),abs(n_dot_l+saturate(wrap)));
    return saturate(albedo)*lerp(saturate(subsurface_tint),float3(1),f)*sgl_wrap_ndl(n_dot_l,wrap);
}
float3 sgl_volume_attenuation(float distance_m,float3 attenuation_coeff) {
    return exp(-max(attenuation_coeff,float3(0))*max(distance_m,0.0));
}
float3 pbr_fresnel_schlick(float c,float3 f,float g=1.0) { return sgl_fresnel_schlick(c,f,g); }
float D_GGX(float a,float nh) { return sgl_d_ggx(a,nh); }
float V_SmithGGXCorrelated(float a,float nv,float nl) { return sgl_v_smith_ggx_correlated(a,nv,nl); }
float3 pbr_split_sum(float3 f,float g,float2 d) { return sgl_split_sum(f,g,d); }
float3 pbr_multiscatter_gain(float3 f,float2 d) { return sgl_multiscatter_gain(f,d); }
float pbr_coat_fresnel(float3 n,float3 v,float s) { return sgl_clearcoat_fresnel(n,v,s); }
float3 volumeAttenuation(float d,float3 c) { return sgl_volume_attenuation(d,c); }
typedef SglSizedLight PbrSizedLight;
PbrSizedLight pbr_sized_light(float3 d,float s,float3 r,float3 v,float2 a) { return sgl_sized_light(d,s,r,v,a); }
