// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The table's inverse matrix and its magnitude and Fresnel weights at a
// perceptual roughness and N.V.
struct RectLightFit {
 float3x3 inverse;
 float2 weights;
};
RectLightFit rect_light_fit(float rough,float nv) {
 let uv=float2(rough,sqrt(1.-nv))*LTC_LUT_SCALE+LTC_LUT_BIAS;
 let t1=lookup_tables.SampleLevel(environment_sampler, float3(uv, LOOKUP_LTC_MATRIX_LAYER), 0.);
 let t2=lookup_tables.SampleLevel(environment_sampler, float3(uv, LOOKUP_LTC_WEIGHTS_LAYER), 0.);
 let inverse=float3x3(float3(t1.x,0.,t1.y),float3(0.,1.,0.),float3(t1.z,0.,t1.w));
 return RectLightFit(inverse,t2.xy);
}
// The fit's specular reflectance for reflectance `f0` at normal and `f90`
// at grazing incidence: its magnitude and Fresnel weights, Schlick's
// f0 + (f90 - f0) (1 - v.h)^5 integrated (Bevy's and ltc_code's take F90 1).
float3 rect_light_specular_weight(RectLightFit fit,float3 f0,float f90) {
 return f0*fit.weights.x+(float3(f90)-f0)*fit.weights.y;
}
// A rectangle's vector form factor at a receiver: its face's, of centre
// `center` and half extents `half_width` and `half_height` relative to the
// receiver, in world space, toward the face, which no receiving normal
// clips; for any unit normal n, ltc_horizon_clip(form, n·form) is the
// face's form factor about n, as ltc_integrate_quad gives it in n's frame.
float3 rect_light_form(float3 center,float3 half_width,float3 half_height) {
 // rect_light_frame's basis is a reflection, which reverses the cross
 // products the edges sum, so world space takes the sum reversed.
 return -ltc_quad_form(center,half_width,half_height);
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
float rect_light_cosine(float3 form,float3 n) {
 let size=length(form);
 if (size<=0.) {
  return 0.;
 }
 let polar=acos(clamp(dot(n,form)/size,-1.,1.));
 let radius=asin(sqrt(min(size,1.)));
 let middle=(polar-radius+min(polar+radius,1.57079632679))*.5;
 return saturate(cos(middle));
}
