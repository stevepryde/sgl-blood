// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// KHR_materials_anisotropy acfcbe65e40c53d6d3aa55a7299982bf2c01c75d.
// Shared authored frame and named KHR bent-normal IBL approximation.
// A tangent that vanishes in unit normal `n`'s plane (a skinned or morphed
// tangent made parallel to its normal, or a ray hit whose vertex tangents
// all vanished) takes the frame an absent tangent takes where its vertex is
// packed (packed_vertex.rs): Duff et al. 2017's orthonormal vector, glam's
// any_orthonormal_vector, and handedness +1 where it has none.

float3 pbr_anisotropy_bent_normal(float3 n,float3 v,float4 axis_strength,float rough) {
 if (axis_strength.w<=0.) {
  return n;
 }
 let perpendicular=cross(n,axis_strength.xyz);
 // Stored half-float axes are reprojected against the sampled receiver normal.
 // At a discontinuity an unresolved frame falls back to the original normal.
 if (dot(perpendicular,perpendicular)<1e-12) {
  return n;
 }
 let b=normalize(perpendicular);
 let projected=v-b*dot(v,b);
 var bent=n;
 if (dot(projected,projected)>1e-12) {
  bent=normalize(projected);
 }
 let a=pow(1.-axis_strength.w*(1.-rough),4.);
 return normalize(lerp(bent,n,a));
}
float3 pbr_anisotropy_reflection(float3 n,float3 v,float4 axis_strength,float rough) {
 let bent=pbr_anisotropy_bent_normal(n,v,axis_strength,rough);
 return normalize(lerp(reflect(-v,bent),bent,pow(rough,4.)));
}
