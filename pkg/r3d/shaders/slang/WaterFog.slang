// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 0 only in transparent draws over a resolved water interval.
[[vk::binding(31, 0)]] ConstantBuffer<Basin> basin;
#ifdef SGL_NATIVE_METAL
[[vk::binding(32, 0)]] Texture2D<float4> water_span;
#else
[[vk::binding(32, 0)]] [format("rg32f")] RWTexture2D<float4> water_span;
#endif

float3 frame_fog(float3 color,float2 pixel,float depth) {
 return frame_fog_premultiplied(color,float3(1.),pixel,depth);
}
float3 frame_fog_premultiplied(float3 color,float3 alpha,float2 pixel,float depth) {
#ifdef SGL_RASTER
 if (!SGL_WATER_FOG) {
  if ((frame.flags&FRAME_FOG)==0u) { return color; }
  return fog_composite_premultiplied(color,alpha,fog_volume_sample(fog_volume,fog_sampler,pixel/view.viewport,depth,fogParameters()));
 }
#endif
 let uv=pixel/view.viewport;
 let interval=water_span[int2(pixel)].xy;
 // The sign marks total internal reflection. Discard the entire
 // fragment, including alpha, transmitted light and temporal masks.
 if (interval.y<0. && depth> -interval.y) {discard;}
 let span=min(abs(interval),float2(depth));
 if (span.x>=span.y) {
  return fog_composite_premultiplied(color,alpha,air_to(uv,depth,false));
 }
 // Convert axial depth to metres along this ray, also off axis.
 var distance=span.y-span.x;
 if (projection_perspective(view.projection)) {
  let h=mul(float4(fog_froxel_ndc(uv),1.,1.), view.inverse_view_projection);
  let ray=normalize(h.xyz/h.w-view.eye_mip_bias.xyz);
  distance/=-(mul(float4(ray,0.), view.view)).z;
 }
 let back=fog_composite_premultiplied(color,alpha,air_segment(uv,span.y,depth,false));
 return fog_composite_premultiplied(through_water(back,alpha,distance),alpha,air_to(uv,span.x,false));
}
// Masked sprites have opaque depth. Wet composites apply both media
// in the resolve. Incident radiance always uses ordinary frame fog.
float3 masked_fog(float3 color,float2 pixel,float depth) {
 return color;
}
