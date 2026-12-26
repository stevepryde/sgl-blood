// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// KHR_materials_anisotropy acfcbe65e40c53d6d3aa55a7299982bf2c01c75d.
// Shared authored frame and named KHR bent-normal IBL approximation.
// A tangent that vanishes in unit normal `n`'s plane (a skinned or morphed
// tangent made parallel to its normal, or a ray hit whose vertex tangents
// all vanished) takes the frame an absent tangent takes where its vertex is
// packed (packed_vertex.rs): Duff et al. 2017's orthonormal vector, glam's
// any_orthonormal_vector, and handedness +1 where it has none.
float3x3 pbr_tangent_frame(float3 n,float4 tangent) {
 let projected=tangent.xyz-n*dot(n,tangent.xyz);
 float3 t = {};
 if (dot(projected,projected)<1e-12) {
  let hemisphere=select(n.z>=0., 1., -1.);
  let a=-1./(hemisphere+n.z);
  let b=n.x*n.y*a;
  t=float3(b,hemisphere+n.y*n.y*a,-n.y);
 } else {
  t=normalize(projected);
 }
 let handedness=select(tangent.w==0., 1., tangent.w);
 return float3x3(t,cross(n,t)*handedness,n);
}
float4 pbr_resolve_anisotropy(float3 n,float3x3 frame,float material_strength,float rotation,bool textured,float3 texel) {
 if (material_strength<=0.) {
  return float4(0.);
 }
 var direction=float2(1.,0.);
 var strength=material_strength;
 if (textured) {
  let raw=texel.rg*2.-float2(1.);
  if (dot(raw,raw)>0.) {
   direction=normalize(raw);
  }
  strength*=texel.b;
 }
 let c=cos(rotation);
 let s=sin(rotation);
 let rotated=float2(c*direction.x-s*direction.y,s*direction.x+c*direction.y);
 let axis=frame[0]*rotated.x+frame[1]*rotated.y;
 let projected=axis-n*dot(n,axis);
 // A map normal parallel to the authored axis has no unique projection.
 // Its perpendicular authored column supplies a deterministic tangent limit,
 // and where the map normal is parallel to that column too (the axis along
 // the bitangent and a normal turned onto it), the tangent column, which
 // the frame keeps perpendicular to it, so the axis is never normalised
 // from zero.
 var t=projected;
 if (dot(t,t)<1e-12) {
  t=frame[1]-n*dot(n,frame[1]);
 }
 if (dot(t,t)<1e-12) {
  t=frame[0]-n*dot(n,frame[0]);
 }
 return float4(normalize(t),clamp(strength,0.,1.));
}
