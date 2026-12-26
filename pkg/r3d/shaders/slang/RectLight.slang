// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A rectangle light's integral over its face: linearly transformed cosines
// (Heitz, Dupuy, Hill and Neubelt 2016, "Real-Time Polygonal-Light Shading
// with Linearly Transformed Cosines"). Reads `lookup_tables` (its fit's
// layers, lookup_tables.wgsl) and `environment_sampler`.
//
// Ported from Bevy 9d12036's crates/bevy_pbr/src/render/pbr_lighting.wesl
// (ltc_integrate_edge, ltc_integrate_quad and rect_light's table lookup and
// Fresnel weight), MIT OR Apache-2.0 (../../LICENSE-bevy.txt), with the fit
// of selfshadow/ltc_code (../../LICENSE-ltc-code.txt). Changes: the horizon
// clips the polygon's vector form factor as it clips a sphere's, from the
// fit's table, as ltc_code's own LTC_Evaluate does and Bevy's TODO
// proposes, in place of clipping the polygon, which costs more; the
// rectangle is transformed as its centre and half extents; and the tangent
// toward the view falls back to any tangent when the view is along the
// normal, where Bevy's normalizes a zero vector.
// Texel centres of the 64² table's first and last texels, from [0, 1].
static const float LTC_LUT_SCALE=63./64.;
static const float LTC_LUT_BIAS=.5/64.;

// The fit's specular reflectance for reflectance `f0` at normal and `f90`
// at grazing incidence: its magnitude and Fresnel weights, Schlick's
// f0 + (f90 - f0) (1 - v.h)^5 integrated (Bevy's and ltc_code's take F90 1).

// One edge's vector form factor on the unit sphere: Eq. 11 with the
// polynomial fit of Hill and Heitz's 2016 talk, with its 1 / 2π.
float3 ltc_integrate_edge_vec(float3 v1,float3 v2) {
 let x=dot(v1,v2);
 let y=abs(x);
 let a=.8543985+(.4965155+.0145206*y)*y;
 let b=3.417594+(4.1616724+y)*y;
 let v=a/b;
 let theta_sintheta=select(x>0., v, .5*rsqrt(max(1.-x*x,1e-7))-v);
 return cross(v1,v2)*theta_sintheta;
}
// A rectangle relative to a receiver, in the receiver's frame for its unit
// normal and view: the tangent toward the view, the bitangent and the normal
// (ltc_integrate_quad's basis).
struct RectLightFrame {
 float3 center;
 float3 half_width;
 float3 half_height;
};
RectLightFrame rect_light_frame(float3 n,float3 v,float3 center,float3 half_width,float3 half_height) {
 var t1=v-n*dot(v,n);
 if (dot(t1,t1)<1e-10) {
  // Any tangent: the fit is symmetric about the normal at normal incidence.
  t1=select(abs(n.x)>.9, float3(0.,1.,0.), float3(1.,0.,0.))-n*select(abs(n.x)>.9, n.y, n.x);
 }
 t1=normalize(t1);
 let basis=transpose(float3x3(t1,-cross(n,t1),n));
 return RectLightFrame(mul(center,basis),mul(half_width,basis),mul(half_height,basis));
}
// The cosine-weighted integral over the rectangle in `frame` of the
// distribution `inverse` transforms the clamped cosine into: the form
// factor for the identity. Its corners wind as Bevy's do about its normal.
// The horizon clips it as it clips a sphere of the same vector form factor,
// from the fit's table (ltc_code's LTC_Evaluate; Hill and Heitz 2016,
// slides 87-102).
float ltc_integrate_quad(RectLightFrame frame,float3x3 inverse) {
 let form=ltc_quad_form(mul(frame.center,inverse),mul(frame.half_width,inverse),mul(frame.half_height,inverse));
 return ltc_horizon_clip(form,form.z);
}
// The unclipped vector form factor of the rectangle of centre `c` and half
// extents `w` and `h`, relative to the point it lights, in the winding
// ltc_integrate_quad's frame gives it: toward the face when that frame's
// basis (rect_light_frame, a reflection) maps it.
float3 ltc_quad_form(float3 c,float3 w,float3 h) {
 let l0=normalize(c+w-h);
 let l1=normalize(c-w-h);
 let l2=normalize(c-w+h);
 let l3=normalize(c+w+h);
 return ltc_integrate_edge_vec(l0,l1)+ltc_integrate_edge_vec(l1,l2)+ltc_integrate_edge_vec(l2,l3)+ltc_integrate_edge_vec(l3,l0);
}
// The form factor of a light of vector form factor `form` whose component
// along the receiving normal is `z`: the horizon-clipped sphere of that
// vector form factor, from the fit's table.
float ltc_horizon_clip(float3 form,float z) {
 let size=length(form);
 if (size<=0.) {
  return 0.;
 }
 let uv=float2(z/size*.5+.5,size)*LTC_LUT_SCALE+LTC_LUT_BIAS;
 return size*lookup_tables.SampleLevel(environment_sampler, float3(uv, LOOKUP_LTC_WEIGHTS_LAYER), 0.).w;
}

// The cosine at unit normal `n` of the direction from which a rectangle of
// vector form factor `form` (rect_light_form) lights it on average: the
// sphere of that vector form factor, which ltc_horizon_clip clips, of
// angular radius asin(√|form|) about the form's direction (Hill and Heitz
// 2016), shows above n's horizon the band of polar angles from its nearest
// edge to its farthest or the horizon, whichever is nearer, and this is the
// cosine at that band's middle. A face whole above the horizon gives the
// form's own direction, its vector irradiance; one that sinks below it
// gives a cosine that falls to 0 as the last of the sphere sets, where its
// clipped form factor does; one wholly below gives 0 (D-125).
