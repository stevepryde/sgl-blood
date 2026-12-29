// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Camera lighting group 3, alongside the optional shadow mask.
[[vk::binding(13, 3)]] ConstantBuffer<WaterProjection> caustic_basin;
[[vk::binding(14, 3)]] Texture3D<float4> caustic_light;

float3 water_radiance(uint index,float3 position,float3 radiance) {
 if (!SGL_CAUSTICS) { return radiance; }
 if (index!=caustic_basin.light) {
  return radiance;
 }
 let local=position-caustic_basin.origin;
 let uv=local.xz/caustic_basin.extent;
 let depth=-local.y;
 if (any(uv<float2(0.)) || any(uv>float2(1.)) || depth<caustic_basin.depths.x || depth>caustic_basin.depths.y) {
  return radiance;
 }
 let fraction=(depth-caustic_basin.depths.x)/(caustic_basin.depths.y-caustic_basin.depths.x);
 let layer=(fraction*float(caustic_basin.layers-1u)+0.5)/float(caustic_basin.layers);
 return radiance*caustic_light.SampleLevel(linear_sampler, float3(uv,layer), 0.).rgb;
}
