// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The frame's volumetric fog over what a draw shades at frame position
// `pixel` (a fragment's position xy) and `view_depth` metres deep (one over
// a perspective fragment's position w): its volume sampled where the point
// lies (fog_volume_sample), while FRAME_FOG is set. Reads `view`,
// `frame`, `fog_volume` and `fog_sampler`.
float3 frame_fog(float3 color,float2 pixel,float view_depth) {
 return frame_fog_premultiplied(color,float3(1.),pixel,view_depth);
}
// frame_fog of `color` premultiplied by a coverage of `alpha`, each
// channel's own (fog_composite_premultiplied): a blended surface's colour.
float3 frame_fog_premultiplied(float3 color,float3 alpha,float2 pixel,float view_depth) {
 if ((frame.flags&FRAME_FOG)==0u) {
  return color;
 }
 return fog_composite_premultiplied(color,alpha,fog_volume_sample(fog_volume,fog_sampler,pixel/view.viewport,view_depth,fogParameters()));
}
// Masked sprites have opaque depth. Wet composites apply both media
// in the resolve. Incident radiance always uses ordinary frame fog.
float3 masked_fog(float3 color,float2 pixel,float depth) {
 return frame_fog(color,pixel,depth);
}
