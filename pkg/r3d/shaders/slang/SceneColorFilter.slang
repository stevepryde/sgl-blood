// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Dimensions.slang"
// A linear sampler's filtered read of the scene colour, within
// scene_color.wgsl's bound, for the passes that filter the completed frame:
// post (stages/post/inputs.wgsl) and depth of field's prefilter
// (stages/depth_of_field.wgsl).
//
// The edge-clamping linear sampler's bilinear filter of `input` at `uv`,
// `offset` texels across, with every texel read through finite_scene_color:
// the hardware filter of a texel of +infinity gives infinity or NaN before
// any bound can act, so a filtered read of the completed scene whose result
// is not finite, which only an infinite or NaN texel makes it, is taken
// again through this. A NaN texel, outside the scene colour contract
// (scene_color.wgsl), may still read as NaN.
float4 bounded_filter(Texture2D<float4> input,float2 uv,int2 offset) {
 let size=int2(textureDimensions(input));
 let position=uv*float2(size)-.5+float2(offset);
 let corner=floor(position);
 let weight=position-corner;
 // The sampler clamps to the edge.
 let low=clamp(int2(corner),int2(0),size-1);
 let high=clamp(int2(corner)+1,int2(0),size-1);
 let top=lerp(
  finite_scene_color(input[low]),
  finite_scene_color(input[int2(high.x,low.y)]),
  weight.x);
 let bottom=lerp(
  finite_scene_color(input[int2(low.x,high.y)]),
  finite_scene_color(input[high]),
  weight.x);
 return lerp(top,bottom,weight.y);
}
// `sampled`, the linear sampler's filter of `input` at `uv`, `offset`
// texels across, where it is finite, as it is wherever the footprint is
// finite, so a finite scene reads exactly as sampled; else
// bounded_filter's.
float4 finite_filtered(Texture2D<float4> input,float4 sampled,float2 uv,int2 offset) {
 if (all_finite(sampled)) {
  return sampled;
 }
 return bounded_filter(input,uv,offset);
}
