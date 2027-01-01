// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
// Live grid (D-211). Bias half a cell into the space in front of a
// surface, as in Godot ed1daf0's SDFGI normal_bias (gi.glsl 195).
// A probe miss has no surface, so it samples the unshifted probe.
// Return local irradiance / PI and sky occlusion, faded at the boundary.
float4 grid_sample(float3 position,float3 geometry_normal) {
 if (frame.grid_cell_size_padding.xyz.x==0.) { return float4(0.); }
 let resolution=float3(textureDimensions(light_grid));
 var cells=(position-frame.grid_origin_step.xyz)/frame.grid_cell_size_padding.xyz;
 if (dot(geometry_normal,geometry_normal)>0.) {
  cells+=normalize(geometry_normal)*.5;
 }
 let share=volume_share(cells,resolution);
 if (share<=0.) { return float4(0.); }
 var p=clamp(cells,float3(.5),resolution-float3(.5));
 let s=frame.grid_origin_step.w;
 if (s>0.) {
  let u=p-float3(.5);
  let f=frac(u);
  let w=.5*(1.-s);
  var edged=step(float3(.5),f);
  if (w>1e-4) { edged=smoothstep(float3(.5-w),float3(.5+w),f); }
  p=floor(u)+lerp(f,edged,min(s*4.,1.))+float3(.5);
 }
 return light_grid.SampleLevel(linear_sampler, p/resolution, 0.)*share;
}
// The horizon of the former live baseline (D-188). Even a partially
// sky-lit surface keeps full sun once it clears the horizon.

// One rule for forward surfaces, ray hits and deferred completion. The
// game field supplies a floor under GI, never a second copy of its light.
float4 grid_indirect(float4 field,float3 normal,float environment_scale,VolumeLight gi) {
 let sky=1.-field.a;
 let rest=1.-gi.share;
 var light=max(gi.light,field.rgb)*gi.share;
 if (rest>0.) {
  light+=(field.rgb+frame_ambient(normal,environment_scale)*sky)*rest;
 }
 return float4(light,min(gi.sky_visibility,sky)*gi.share+sky*rest);
}
