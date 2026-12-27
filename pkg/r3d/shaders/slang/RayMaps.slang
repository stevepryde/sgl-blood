// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Separate non-uniform view and sampler indices as in Bevy Solari
// (b56fc29, raytracing_scene_bindings.wgsl), explicit cone level as in
// Wicked Engine (2ff1d9e, surfaceHF.hlsli). The two chain words of a
// header with no software levels name the raster views instead.
#ifdef RAY_MAPS
[[vk::binding(0, 2)]] Texture2D<float4> ray_maps[];
[[vk::binding(1, 2)]] SamplerState ray_samplers[];

#endif
float4 scene_sample_image(uint image,float2 uv,uint state,bool srgb,uint2 size,float lod) {
#ifdef RAY_MAPS
 if (scene_source[image+SCENE_IMAGE_LEVELS]!=0u) {
  return scene_sample_software(image,uv,state,srgb,size,lod);
 }
 let view=scene_source[image+select(srgb, SCENE_IMAGE_COLOR_CHAIN, SCENE_IMAGE_DATA_CHAIN)];
 let filter_bit=select(lod>0., SAMPLER_MIN_LINEAR, SAMPLER_MAG_LINEAR);
 let index=sampler_wrap_mode(state,0u)+3u*sampler_wrap_mode(state,1u)+select((state&filter_bit)!=0u, 9u, 0u);
 // Resolve nearest ties toward the finer level, as the software sampler
 // does. The hardware clamps to the view and blends fractional levels.
 var level=max(lod,0.);
 let mip=sampler_mip_filter(state);
 if (mip==SAMPLER_MIP_NONE) {
  level=0.;
 } else if (mip==SAMPLER_MIP_NEAREST) {
  level=ceil(level+.5)-1.;
 }
#ifdef SGL_NATIVE_SPIRV
 return ray_maps[NonUniformResourceIndex(view)].SampleLevel(ray_samplers[NonUniformResourceIndex(index)], uv, level);
#else
 return ray_maps[view].SampleLevel(ray_samplers[index], uv, level);
#endif
#else
 return scene_sample_software(image,uv,state,srgb,size,lod);
#endif
}
