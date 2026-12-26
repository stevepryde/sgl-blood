// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
struct Basin {
 float3 low;
 float ior;
 float3 high;
 uint side;
 float3 extinction;
 float sky_affect;
 float3 scatter;
 uint flags;
 float bound;
 float spacing;
 float2 grid_origin;
};
static const float4 CLEAR_AIR = float4(0.,0.,0.,1.);
float4 air_to(float2 uv,float depth,bool sky_hit) {
 if ((frame.flags&FRAME_FOG)==0u || depth<=0.) {return CLEAR_AIR;}
 if (sky_hit) {
  return fog_volume.SampleLevel(fog_sampler, fog_sky_coordinate(uv,fogParameters()), 0.);
 }
 return fog_volume_sample(fog_volume,fog_sampler,uv,depth,fogParameters());
}
// Remove the cumulative prefix before applying the sky share to the
// remaining interval. Mixing the prefix first changes the denominator.
float4 air_segment(float2 uv,float start_depth,float stop_depth,bool sky_hit) {
 if (start_depth>=stop_depth || (frame.flags&FRAME_FOG)==0u) {return CLEAR_AIR;}
 if (sky_hit && start_depth>=fog_layout_length(fogParameters())) {return CLEAR_AIR;}
 // Both air intervals take the sky share. Only the final interval
 // reaches the sky slice, the foreground ends at the basin.
 let end=air_to(uv,stop_depth,sky_hit && stop_depth==SCENE_DEPTH_FAR);
 let begin=air_to(uv,start_depth,false);
 if (begin.a<=0.) {return CLEAR_AIR;}
 let segment=clamp((end-begin*float4(1.,1.,1.,0.))/begin.a,float4(0.),float4(float3(SCENE_COLOR_MAX),1.));
 return lerp(CLEAR_AIR,segment,select(sky_hit, basin.sky_affect, 1.));
}
float3 through_water(float3 color,float3 alpha,float distance) {
 return lerp(basin.scatter*alpha,color,volumeAttenuation(distance,basin.extinction));
}
