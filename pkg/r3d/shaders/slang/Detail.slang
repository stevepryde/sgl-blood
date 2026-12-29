// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Linear RGB normals, sampled at neutral mip bias as for the base lobe.
[[vk::binding(26, 2)]] Texture2D<float4> detail_map;
[[vk::binding(27, 2)]] SamplerState detail_sampler;

float3 detail_raw(float2 uv) {
 return material_raw_normal(detail_map.Sample(detail_sampler, uv));
}

// Hill & Barré-Brisebois, Blending in Detail (2012), UDN. Accumulate
// the detail XY perturbation in world space. For three projections,
// project the weighted sum onto the tangent plane following Mikkelsen,
// Surface Gradient-Based Bump Mapping Framework (JCGT 2020, sec. 5).
// Flat detail leaves even a tilted base normal alone.
SurfaceNormalSample material_detail(Fragment i,bool front,SurfaceNormalSample base) {
 if (!SGL_DETAIL) { return base; }
 if (!normal_maps_enabled) {
  return base;
 }
 let n=surface_geometry_normal(i,front);
 let distance_to_eye=distance(view.eye_mip_bias.xyz,i.world);
 let amount=modifiers.strength*(1.-smoothstep(modifiers.fade_start,modifiers.fade_end,distance_to_eye));
 float3 perturbation = {};
 float variance = {};
 if (modifiers.triplanar!=0u) {
  let p=i.world*modifiers.scale;
  let x=detail_raw(p.yz);
  let y=detail_raw(p.zx);
  let z=detail_raw(p.xy);
  let squared=n*n;
  let weights=squared*squared;
  let w=weights/dot(weights,float3(1.));
  // Normal Y points along decreasing V, as in map_uv_texel_frame.
  let delta=w.x*float3(0.,x.x,-x.y)+w.y*float3(-y.y,0.,y.x)+w.z*float3(z.x,-z.y,0.);
  // Reverse the entire frame on an authored back, as surface_derivative_frame does.
  perturbation=select(front, 1., -1.)*(delta-n*dot(delta,n));
  variance=dot(w*w,float3(pbr_toksvig_variance(x,amount),pbr_toksvig_variance(y,amount),pbr_toksvig_variance(z,amount)));
 } else {
  let raw=detail_raw(i.uv*modifiers.scale);
  let frame_uv=surface_derivative_frame(i,front,i.uv);
  perturbation=frame_uv[0]*raw.x+frame_uv[1]*raw.y;
  variance=pbr_toksvig_variance(raw,amount);
 }
 if (amount==0.) {
  return base;
 }
 let combined=base.normal+amount*perturbation;
 let normal=select(dot(combined,combined)>0., normalize(combined), base.normal);
 return SurfaceNormalSample(normal,min(base.variance+variance,PBR_TOKSVIG_MAX_VARIANCE));
}
