// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A rasterized fragment's sample of the bound material's maps
// (specs/sgl3d-architecture.md, Material samplers). Group 2's one sampler,
// tex_sampler, samples every map binding in its state. A binding in another
// state is sampled here in the shader, as Vulkan's texel filtering and image
// level selection define it, where its bit (by MATERIAL_SLOT_*) is set in
// the pipeline constant material_shader_sampled_maps
// (view::pipelines::Variant::shader_sampled). Each call names its slot, so
// a pipeline compiles the shader path in for those bindings alone, and one
// of a material whose maps share one state pays nothing for it.
[[vk::constant_id(110)]] const uint material_shader_sampled_maps = 0u;
[[vk::constant_id(137)]] const bool material_maps_enabled = true;
// Texel `p` of level `level` of `map`, `size` texels, wrapped by `state`.
float4 material_sampling_load(Texture2D<float4> map,int2 p,int level,int2 size,uint state) {
 let x=sampler_wrap(p.x,size.x,sampler_wrap_mode(state,0u));
 let y=sampler_wrap(p.y,size.y,sampler_wrap_mode(state,1u));
 return map.Load(int3(int2(x,y), level));
}
// Level `level` of `map` at `uv`: its texel there or, `linear`, the four
// nearest texel centres blended (Vulkan, Texel Nearest and Linear
// Filtering), each wrapped by `state`.
float4 material_sampling_level(Texture2D<float4> map,float2 uv,int level,bool linearValue,uint state) {
 let size=int2(textureDimensions(map,level));
 let p=uv*float2(size);
 if (!linearValue) {
  return material_sampling_load(map,int2(floor(p)),level,size,state);
 }
 let footprint=sampler_linear(p);
 let i=footprint.texel;
 let f=footprint.weight;
 let low=lerp(material_sampling_load(map,i,level,size,state),material_sampling_load(map,i+int2(1,0),level,size,state),f.x);
 let high=lerp(material_sampling_load(map,i+int2(0,1),level,size,state),material_sampling_load(map,i+int2(1,1),level,size,state),f.x);
 return lerp(low,high,f.y);
}
// `map` at `uv` under sampler state `state` with level-of-detail bias
// `bias`, as Vulkan's image level selection takes it: the level of detail
// is the log2 of the longer of uv's screen derivatives in level-0 texels
// (its isotropic ρmax) plus the bias. At 0 or below the map is magnified:
// level 0 through the magnification filter. Above, the minification filter
// takes level 0 without mipmaps, the nearest level (half rounding down) with
// nearest mip selection, else the two nearest levels blended. No
// anisotropic filtering.
float4 material_sample_in_shader(Texture2D<float4> map,float2 uv,float bias,uint state) {
 let size=float2(textureDimensions(map));
 let lod=log2(max(length(ddx(uv)*size),length(ddy(uv)*size)))+bias;
 if (!(lod>0.)) {
  return material_sampling_level(map,uv,0,(state&SAMPLER_MAG_LINEAR)!=0u,state);
 }
 let linearValue=(state&SAMPLER_MIN_LINEAR)!=0u;
 let mip=sampler_mip_filter(state);
 if (mip==SAMPLER_MIP_NONE) {
  return material_sampling_level(map,uv,0,linearValue,state);
 }
 let last=int(textureNumLevels(map))-1;
 let d=min(lod,float(last));
 if (mip==SAMPLER_MIP_NEAREST) {
  return material_sampling_level(map,uv,int(ceil(d+.5))-1,linearValue,state);
 }
 let level=int(floor(d));
 let finer=material_sampling_level(map,uv,level,linearValue,state);
 let coarser=material_sampling_level(map,uv,min(level+1,last),linearValue,state);
 return lerp(finer,coarser,d-floor(d));
}
// Whether the bound material's map binding `slot` (MATERIAL_SLOT_*)
// samples the second UV set, and whether through a transform: never in the
// pipelines of a material none of whose maps does (material_uv1_enabled,
// material_transforms_enabled), else as its record's map_uv_bits say.
bool material_map_on_uv1(uint slot) {
 return material_uv1_enabled && (material.map_uv_bits&(1u<<slot))!=0u;
}
bool material_map_transformed(uint slot) {
 return material_transforms_enabled && (material.map_uv_bits&(1u<<(slot+MAP_UV_TRANSFORMED_SHIFT)))!=0u;
}
// Where the bound material's map binding `slot` samples at a fragment
// whose first and second UV sets are `uv` and `uv1`
// (specs/sgl3d-architecture.md, Material map coordinates): its set, through
// its transform. The one resolution of every raster pass.
float2 material_map_uv(uint slot,float2 uv,float2 uv1) {
 var coordinates=uv;
 if (material_map_on_uv1(slot)) {
  coordinates=uv1;
 }
 if (material_map_transformed(slot)) {
  coordinates=map_uv_transform(raster_map_uv(slot),coordinates);
 }
 return coordinates;
}
// The bound material's map `map`, in binding `slot` (MATERIAL_SLOT_*), at
// `uv` with level-of-detail bias `bias`: through group 2's sampler, or in
// the shader where its state is another.
float4 material_map_sample(Texture2D<float4> map,uint slot,float2 uv,float bias) {
 if (!material_maps_enabled) {
  if (slot==MATERIAL_SLOT_RELIEF || slot==MATERIAL_SLOT_COAT_NORMAL) {
   return float4(128./255.,128./255.,1.,1.);
  }
  return float4(1.);
 }
 if ((material_shader_sampled_maps&(1u<<slot))!=0u) {
  return material_sample_in_shader(map,uv,bias,material_map_sampler(material.map_samplers,slot));
 }
 return map.SampleBias(tex_sampler,uv,bias);
}
// The bound material's map `map`, in binding `slot` one past the record's
// sixteen (MATERIAL_FIRST_MORE_SLOT on), at a fragment whose first and second
// UV sets are `uv` and `uv1`, with level-of-detail bias `bias`: its set,
// transform and sampler state from group 2's word for those bindings
// (material_more_map_*), which only these samples read; material_map_uv's
// and material_map_sample's twin for them.
float4 material_more_map_sample(Texture2D<float4> map,uint slot,float2 uv,float2 uv1,float bias) {
 if (!material_maps_enabled) { return float4(1.); }
 let word=material_bindings.more_maps;
 var coordinates=uv;
 if (material_uv1_enabled && material_more_map_on_uv1(word,slot)) {
  coordinates=uv1;
 }
 if (material_transforms_enabled && material_more_map_transformed(word,slot)) {
  coordinates=map_uv_transform(raster_map_uv(slot),coordinates);
 }
 if ((material_shader_sampled_maps&(1u<<slot))!=0u) {
  return material_sample_in_shader(map,coordinates,bias,material_more_map_sampler(word,slot));
 }
 return map.SampleBias(tex_sampler,coordinates,bias);
}

uint2 textureDimensions(Texture2D<float4> tex, uint mip) {
 uint w,h,levels;
 tex.GetDimensions(mip,w,h,levels);
 return uint2(w,h);
}
uint textureNumLevels(Texture2D<float4> tex) {
 uint w,h,levels;
 tex.GetDimensions(0,w,h,levels);
 return levels;
}
