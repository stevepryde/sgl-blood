// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A surface's specular lobes as its environment, probes and reflections
// light them: the base and, on a coated surface, the coat. The one owner of
// each lobe's response and direction, of the lobe a screen-space method
// traces and of the formula that composes the method's result into it
// (occlusion.wgsl occludes a lobe's environment), which
// source completion and composition (stages/reflections/source.wgsl) and lit
// shading (surface.wgsl: probe captures, ray hits and blended surfaces) call.
// The response is the split sum's single scattering (pbr_split_sum), the base's
// toward its F90 (surface_f90) and the coat's toward 1, the base beneath the
// coat's Fresnel and the coat weighted by its strength, as three.js
// 0.185.1's PhysicalLightingModel.finish layers them; the base reflects along the KHR anisotropy bent normal
// (anisotropy.wgsl), the coat along its normal's mirror direction, each bent
// toward its normal with roughness.
struct SpecularLobe {
 float3 response;
 // The direction the lobe takes its environment from.
 float3 direction;
 // Perceptual roughness.
 float roughness;
 // The cosine between the lobe's normal and the view.
 float nv;
};
static const uint SPECULAR_BASE=0u;
static const uint SPECULAR_COAT=1u;
// The cosine between a lobe's `normal` and the `view`, at which its DFG
// table is read.
float specular_nv(float3 normal,float3 view) {
 return max(dot(normal,view),0.);
}
float3 specular_coat_direction(float3 coat_normal,float3 view,float coat_roughness) {
 let coat_mirror=reflect(-view,coat_normal);
 return normalize(lerp(coat_mirror,coat_normal,pow(coat_roughness,4.)));
}
float3 specular_base_response(float3 f0,float f90,float2 base_dfg,float coat_fresnel) {
 return pbr_split_sum(f0,f90,base_dfg)*(1.-coat_fresnel);
}
float3 specular_coat_response(float3 coat_normal,float3 view,float coat,float coat_roughness,Texture2DArray<float4> tables,SamplerState filtering) {
 var coat_dfg=float2(0.);
 if (coat>0.) {
  coat_dfg=lookup_dfg(tables,filtering,specular_nv(coat_normal,view),coat_roughness);
 }
 return pbr_split_sum(float3(.04),1.,coat_dfg)*coat;
}
// The base lobe and the coat's (no response without a coat) of a surface
// seen along `view`, its base reflecting `f0` at normal and `f90` at
// grazing incidence. `base_dfg` is the DFG table at the base's
// specular_nv and `roughness`, which the caller has read for its own terms;
// the coat's is read from `tables`, filtered by `filtering`
// (lookup_tables.wgsl), only on a coated surface.
SpecularLobe[2] specular_lobes(float3 normal,float3 coat_normal,float3 view,float3 f0,float f90,float roughness,float2 base_dfg,float coat,float coat_roughness,float4 anisotropy,Texture2DArray<float4> tables,SamplerState filtering) {
 let nv=specular_nv(normal,view);
 let coat_nv=specular_nv(coat_normal,view);
 let coat_fresnel=pbr_coat_fresnel(coat_normal,view,coat);
 let base_response=specular_base_response(f0,f90,base_dfg,coat_fresnel);
 let base_direction=pbr_anisotropy_reflection(normal,view,anisotropy,roughness);
 let coat_response=specular_coat_response(coat_normal,view,coat,coat_roughness,tables,filtering);
 let coat_direction=specular_coat_direction(coat_normal,view,coat_roughness);
 return {SpecularLobe(base_response,base_direction,roughness,nv),SpecularLobe(coat_response,coat_direction,coat_roughness,coat_nv)};
}
// The dominant reflection direction along which a surface's primary specular
// lobe gathers sky visibility (xyz) and its alpha roughness (w): the lobe's
// reflection direction bent toward its normal by alpha roughness, clamped to
// the geometric tangent plane's horizon so grazing normal-mapped reflections
// keep grazing rays above the receiver plane.
float4 specular_dominant_sky_direction(float3 normal,float3 coat_normal,float3 geometry_normal,float3 view,float roughness,float coat,float coat_roughness,float4 anisotropy) {
 let coated=coat>0. && dot(coat_normal,coat_normal)>1e-12;
 let lobe_normal=select(coated, coat_normal, normal);
 let lobe_roughness=select(coated, coat_roughness, roughness);
 float3 lobe_direction = {};
 if (coated) {
  lobe_direction=specular_coat_direction(lobe_normal,view,lobe_roughness);
 } else {
  lobe_direction=pbr_anisotropy_reflection(lobe_normal,view,anisotropy,lobe_roughness);
 }
 let alpha=saturate(lobe_roughness*lobe_roughness);
 let mixed=lerp(lobe_direction,lobe_normal,alpha);
 var direction=lobe_normal;
 if (dot(mixed,mixed)>1e-12) {
  direction=normalize(mixed);
 }
 var plane=lobe_normal;
 if (dot(geometry_normal,geometry_normal)>1e-12) {
  plane=normalize(geometry_normal);
 }
 let below=dot(direction,plane);
 if (below<0.) {
  let projected=direction-plane*below;
  direction=select(dot(projected,projected)>1e-12, normalize(projected), plane);
 }
 return float4(direction,alpha);
}
// The lobe a screen-space method traces: the coat of a coated surface, else
// the base. The G-buffer's traced normal and roughness
// (gbuffer_reflection_normal, gbuffer_traced_roughness) select by it.
uint specular_traced_lobe(float coat) {
 return select(coat>0., SPECULAR_COAT, SPECULAR_BASE);
}
// The split-sum response of the lobe a screen-space method traces
// (specular_traced_lobe): matches specular_lobes without computing reflection
// directions or reading the unselected lobe's DFG table.
float3 specular_traced_response(float3 normal,float3 coat_normal,float3 view,float3 f0,float f90,float roughness,float coat,float coat_roughness,Texture2DArray<float4> tables,SamplerState filtering) {
 if (specular_traced_lobe(coat)==SPECULAR_COAT) {
  return specular_coat_response(coat_normal,view,coat,coat_roughness,tables,filtering);
 }
 let base_dfg=lookup_dfg(tables,filtering,specular_nv(normal,view),roughness);
 return specular_base_response(f0,f90,base_dfg,0.);
}
// Whether a method traces a lobe of perceptual `roughness`: below its
// cutoff, given as the alpha roughness `traced` (the cutoff squared; 0 traces
// nothing).
bool specular_traces(float roughness,float traced) {
 return roughness*roughness<traced;
}
// What a screen-space method returned for a surface's traced lobe at its
// pixel: radiance premultiplied by the confidence in it (rgb) and that
// confidence (a), with the method's cutoff and fade in perceptual roughness
// (specular_trace_fade). A cutoff of 0 is no result: the lobe takes its
// environment specular alone.

// The share of a screen-space method's result a lobe of perceptual
// `roughness` takes: none at the method's `cutoff`, rising smoothly over the
// `fade` of perceptual roughness below it to all, so no seam shows where a
// roughness crosses the cutoff.
float specular_trace_fade(float roughness,float cutoff,float fade) {
 return 1.-smoothstep(cutoff-fade,cutoff,roughness);
}
// The traced lobe's specular: its response times the method's radiance
// (`reflected.rgb`, premultiplied by its confidence `reflected.a`) where the
// lobe takes it (`fade`, specular_trace_fade), and its `fallback` radiance
// for the rest, so the lobe counts once whatever share of it the method
// resolved. Bevy composites its SSR this way, and AMD's SSSR blends the
// environment into each missed ray.

// The share of the traced lobe specular_traced gives its fallback where the
// method's result holds `confidence` and the lobe takes `fade` of it.
float specular_fallback_share(float confidence,float fade) {
 return 1.-saturate(confidence)*saturate(fade);
}
// World rays fill the screen-space misses within the traced lobe.
float specular_world_share(float confidence,float fade) {
 return (1.-saturate(confidence))*saturate(fade);
}
