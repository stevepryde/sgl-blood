// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The scene source's bindings and its readers, for ray queries and pulled
// vertices; its layout is scene_source.wgsl's.
[[vk::binding(1, 1)]] StructuredBuffer<uint> scene_source;
// Binding 2 holds ray entries and both portable BVH levels. Only the walk
// reads the trees. Entry zero starts at the word named by the first word.
[[vk::binding(2, 1)]] StructuredBuffer<uint> scene_instances;
static const uint SCENE_INSTANCE_WORDS=20u;
static const uint SCENE_INSTANCE_INVERSE=0u;
static const uint SCENE_INSTANCE_MESH=16u;
static const uint SCENE_INSTANCE_BVH_ROOT=17u;
static const uint SCENE_INSTANCE_GEOMETRY_MAP=18u;
static const uint SCENE_INSTANCE_RAY_NORMALS=19u;

uint scene_instance_word(uint index) {
 return scene_instances[0]+index*SCENE_INSTANCE_WORDS;
}
uint scene_instance_mesh(uint index) {
 return scene_instances[scene_instance_word(index)+SCENE_INSTANCE_MESH];
}
float4 scene_instance_column(uint at) {
 return asfloat(uint4(scene_instances[at],scene_instances[at+1u],scene_instances[at+2u],scene_instances[at+3u]));
}
float4x4 scene_instance_inverse(uint index) {
 let at=scene_instance_word(index)+SCENE_INSTANCE_INVERSE;
 return float4x4(scene_instance_column(at),scene_instance_column(at+4u),scene_instance_column(at+8u),scene_instance_column(at+12u));
}

// `tangent` and `bitangent` are its position's derivatives along U and V of
// its first UV set. `uv1`, with `tangent1` and `bitangent1` along it, is its
// second set, decoded only where a map of its material samples it
// (scene_decode_hit), else zero.
struct SceneHit {
 bool hit; float distance; float3 position; float3 normal;
 float3 geometric_normal; bool front_face; float2 uv; float4 color;
 uint instance_id; uint instance_flags; uint mesh_id; uint primitive_id;
 uint material_word; float2 barycentrics;
 float3 tangent; float3 bitangent; float4 authored_tangent;
 float2 uv1; float3 tangent1; float3 bitangent1;
};
// A material's record: its values, textures and binding flags
// (MATERIAL_BINDING_*: vertex frames, casting no directional shadow),
// and the word it starts at, where its map bindings' transforms are
// read (scene_map_uv).
struct SceneMaterial {
 Material values;
 uint textures[SCENE_TEXTURES]; uint flags; uint word;
};
float scene_f32(uint at) {
 return asfloat(scene_source[at]);
}
float2 scene_v2(uint at) {
 return float2(scene_f32(at),scene_f32(at+1u));
}
float3 scene_v3(uint at) {
 return float3(scene_f32(at),scene_f32(at+1u),scene_f32(at+2u));
}
float4 scene_v4(uint at) {
 return float4(scene_v3(at),scene_f32(at+3u));
}
// The normal layer whose record starts at word `at`.
NormalLayer scene_normal_layer(uint at) {
 return NormalLayer(scene_v2(at+SCENE_NORMAL_LAYER_CYCLES),scene_f32(at+SCENE_NORMAL_LAYER_SCALE),scene_f32(at+SCENE_NORMAL_LAYER_STRENGTH));
}
float3 scene_material_emission(uint at) {
 return scene_v3(at+SCENE_MATERIAL_EMISSION);
}
uint scene_material_flags(uint at) {
 return scene_source[at+SCENE_MATERIAL_FLAGS];
}
Material scene_material_values(uint at) {
 let layers=at+SCENE_MATERIAL_NORMAL_LAYERS;
 let samplers=at+SCENE_MATERIAL_MAP_SAMPLERS;
 return Material(scene_v4(at+SCENE_MATERIAL_BASE),scene_material_emission(at),scene_f32(at+SCENE_MATERIAL_ENVIRONMENT_SCALE),
 scene_f32(at+SCENE_MATERIAL_METALLIC),scene_f32(at+SCENE_MATERIAL_ROUGHNESS),scene_f32(at+SCENE_MATERIAL_COAT),scene_f32(at+SCENE_MATERIAL_COAT_ROUGHNESS),
 scene_f32(at+SCENE_MATERIAL_NORMAL_SCALE),scene_f32(at+SCENE_MATERIAL_BUMP_SCALE),scene_f32(at+SCENE_MATERIAL_ANISOTROPY_STRENGTH),scene_f32(at+SCENE_MATERIAL_ANISOTROPY_ROTATION),
 scene_f32(at+SCENE_MATERIAL_ALPHA_CUTOFF),scene_source[at+SCENE_MATERIAL_VISIBILITY_GROUP],scene_material_flags(at),
 scene_f32(at+SCENE_MATERIAL_OCCLUSION_STRENGTH),scene_v3(at+SCENE_MATERIAL_SPECULAR_F0),scene_f32(at+SCENE_MATERIAL_SPECULAR),
 NormalLayer[2](scene_normal_layer(layers),scene_normal_layer(layers+SCENE_NORMAL_LAYER_WORDS)),
 scene_source[at+SCENE_MATERIAL_MAPS],scene_f32(at+SCENE_MATERIAL_COAT_NORMAL_SCALE),
 scene_f32(at+SCENE_MATERIAL_IRIDESCENCE),scene_f32(at+SCENE_MATERIAL_IRIDESCENCE_IOR),scene_v2(at+SCENE_MATERIAL_IRIDESCENCE_THICKNESS),
 scene_source[at+SCENE_MATERIAL_MAP_UV_BITS],0u, // Toon words load only on visible toon hits.
 scene_v3(at+SCENE_MATERIAL_ATTENUATION),scene_f32(at+SCENE_MATERIAL_TRANSMISSION),
 scene_f32(at+SCENE_MATERIAL_THICKNESS),scene_f32(at+SCENE_MATERIAL_IOR),scene_f32(at+SCENE_MATERIAL_DISPERSION),0u, // Toon words load only on visible toon hits.
 scene_v3(at+SCENE_MATERIAL_SHEEN),scene_f32(at+SCENE_MATERIAL_SHEEN_ROUGHNESS),
 scene_v3(at+SCENE_MATERIAL_DIFFUSE_TRANSMISSION_COLOR),scene_f32(at+SCENE_MATERIAL_DIFFUSE_TRANSMISSION),
 uint4(scene_source[samplers],scene_source[samplers+1u],scene_source[samplers+2u],scene_source[samplers+3u]));
}
// Texture word `texture` (SCENE_TEXTURE_*) of `material`'s record, read
// from the source: the occlusion and specular maps', which a hit reads only
// where their bits are set.
uint scene_material_texture(SceneMaterial material,uint texture) {
 return scene_source[material.word+SCENE_MATERIAL_TEXTURES+texture];
}
SceneMaterial scene_material(uint at) {
 let first=at+SCENE_MATERIAL_TEXTURES;
 uint textures[SCENE_TEXTURES] = {};
 for (var texture=0u;texture<SCENE_TEXTURES;texture++) {
  textures[texture]=scene_source[first+texture];
 }
 return SceneMaterial(scene_material_values(at),textures,scene_source[at+SCENE_MATERIAL_BINDING_FLAGS],at);
}
uint2 scene_image_size(uint image_word) {
 return uint2(scene_source[image_word+SCENE_IMAGE_WIDTH],scene_source[image_word+SCENE_IMAGE_HEIGHT]);
}
// Specialised only on traces that can see an HDR emission image.
[[vk::constant_id(202)]] const bool ray_hdr_enabled = false;
// Texel `(x, y)` (already wrapped to `0..size`) of an image's level whose
// texels start at `texels` with width `width` and format `format`; a
// BC7 level's row holds its edge's block whole.
float4 scene_texel_wrapped(uint texels,uint width,uint format,uint x,uint y,bool srgb) {
 if (ray_hdr_enabled && format==SCENE_IMAGE_HDR) {
  let at=texels+2u*(y*width+x);
  return float4(unpackHalf2(scene_source[at]),unpackHalf2(scene_source[at+1u]));
 }
 float4 rgba = {};
 if (format==SCENE_IMAGE_BC7) {
  let block=texels+((y>>2u)*((width+3u)>>2u)+(x>>2u))*4u;
  let words=uint4(scene_source[block],scene_source[block+1u],scene_source[block+2u],scene_source[block+3u]);
  rgba=bc7_texel(words,((y&3u)<<2u)|(x&3u));
 } else {
  rgba=unpack4x8unorm(scene_source[texels+y*width+x]);
 }
 if (srgb) {
  return float4(srgb_to_linear(rgba.rgb),rgba.a);
 }
 return rgba;
}
// Texel `p` of an image's level 0, wrapped by sampler state `state`
// (sampler_state.wgsl), decoded from its block when the image is BC7.
float4 scene_texel(uint image_word,int2 p,uint state,bool srgb) {
 let size=scene_image_size(image_word);
 let x=uint(sampler_wrap(p.x,int(size.x),sampler_wrap_mode(state,0u)));
 let y=uint(sampler_wrap(p.y,int(size.y),sampler_wrap_mode(state,1u)));
 return scene_texel_wrapped(image_word+SCENE_IMAGE_TEXELS,size.x,scene_source[image_word+SCENE_IMAGE_FORMAT],x,y,srgb);
}
// Level `level`'s size of an image `size` texels at level 0: each side
// halved, at least one texel (scene::rays, level_size).
uint2 scene_level_size(uint2 size,uint level) {
 return max(size>>uint2(level),uint2(1u));
}
// The words level `level` of an image `size` texels at level 0 takes: a
// word per RGBA8 texel, two per HDR texel, four per whole BC7 block.
uint scene_level_words(uint2 size,uint format,uint level) {
 let at=scene_level_size(size,level);
 if (format==SCENE_IMAGE_BC7) {
  return ((at.x+3u)>>2u)*((at.y+3u)>>2u)*4u;
 }
 return select(ray_hdr_enabled && format==SCENE_IMAGE_HDR, 2u, 1u)*at.x*at.y;
}
// The word where level `level` of the image at `image_word` starts: level
// 0 after its header, a level below it in the chain starting `chain` words
// past the image's first, after the chain's levels above it, at most
// SCENE_IMAGE_MOST_LEVELS.
uint scene_level_texels(uint image_word,uint2 size,uint format,uint chain,uint level) {
 if (level==0u) {
  return image_word+SCENE_IMAGE_TEXELS;
 }
 var at=image_word+chain;
 for (var above=1u;above<min(level,SCENE_IMAGE_MOST_LEVELS);above++) {
  at+=scene_level_words(size,format,above);
 }
 return at;
}
// One level of an image, `size` texels, whose texels start at `texels`, at
// `uv`, wrapped as sampler state `state` says and filtered bilinearly where
// `linear`, else by its nearest texel. Colour texels are decoded before
// filtering, as an sRGB texture's are.
float4 scene_sample_level(uint texels,uint2 size,uint format,float2 uv,uint state,bool linearValue,bool srgb) {
 let isize=int2(size);
 let wrap_x=sampler_wrap_mode(state,0u);
 let wrap_y=sampler_wrap_mode(state,1u);
 uint x0 = {};
 uint x1 = {};
 uint y0 = {};
 uint y1 = {};
 var f=float2(0.);
 var taps=1u;
 if (!linearValue) {
  let p=int2(floor(uv*float2(size)));
  x0=uint(sampler_wrap(p.x,isize.x,wrap_x));
  y0=uint(sampler_wrap(p.y,isize.y,wrap_y));
  x1=x0;
  y1=y0;
 } else {
  let footprint=sampler_linear(uv*float2(size));
  let i=footprint.texel;
  f=footprint.weight;
  x0=uint(sampler_wrap(i.x,isize.x,wrap_x));
  x1=uint(sampler_wrap(i.x+1,isize.x,wrap_x));
  y0=uint(sampler_wrap(i.y,isize.y,wrap_y));
  y1=uint(sampler_wrap(i.y+1,isize.y,wrap_y));
  taps=4u;
 }
 float4 samples[4]={float4(0.),float4(0.),float4(0.),float4(0.)};
 for (var tap=0u;tap<taps;tap++) {
  let x=select((tap&1u)!=0u, x1, x0);
  let y=select((tap&2u)!=0u, y1, y0);
  samples[tap]=scene_texel_wrapped(texels,size.x,format,x,y,srgb);
 }
 if (!linearValue) {
  return samples[0];
 }
 return lerp(lerp(samples[0],samples[1],f.x),lerp(samples[2],samples[3],f.x),f.y);
}
// An image at `uv` under its map binding's sampler state `state`, where a
// ray's cone covers `footprint` of its UV square (surface_ray.wgsl,
// ray_map_footprint), its level of detail explicit, since no fragment
// derivatives exist at a ray hit: half the log2 of the texels the footprint
// covers, the level whose texel spans the footprint's side, as ray cones
// give a hit its level of detail from the texel and world areas of its
// triangle and the cone's width and angle at it (Akenine-Möller et al.,
// "Texture Level of Detail Strategies for Real-Time Ray Tracing", Ray
// Tracing Gems ch. 20, 2019), here with the cone's cross-section over the
// surface's area per unit of the map's coordinates. A level of detail at or
// below 0, a footprint of 0 among them, is magnified: level 0 by the state's
// magnification filter (Vulkan 1.3, Texel Filtering). Above 0 it is
// minified by the state's minification filter and mipmap filter, by the
// same rule: none takes level 0, nearest the level ceil(lod + 0.5) - 1,
// linear the blend of the two levels around it, the level of detail clamped
// to the chain the sample's use has (`SCENE_IMAGE_COLOR_CHAIN` for colour,
// else `SCENE_IMAGE_DATA_CHAIN`); an image without one has level 0 alone.
float4 scene_sample_texture(uint image_word,float2 uv,uint state,bool srgb,float footprint) {
#ifdef WORLD_TRACE
 // The traversal's alpha test also samples the base map.
 if (!ray_textures_enabled) { return float4(1.); }
#endif
 if (image_word==0u) {
  return float4(1.);
 }
 let size=scene_image_size(image_word);
 var lod=0.;
 if (footprint>0.) {
  // HDR fields can be a single row. The longer side of the equivalent
  // square UV footprint sets its mip, as the maximum texel derivative
  // does in isotropic filtering. Keep authored maps on their area rule.
  var texels=float(size.x)*float(size.y);
  if (ray_hdr_enabled && scene_source[image_word+SCENE_IMAGE_FORMAT]==SCENE_IMAGE_HDR) {
   let side=float(max(size.x,size.y));
   texels=side*side;
  }
  lod=.5*log2(footprint*texels);
 }
 return scene_sample_image(image_word,uv,state,srgb,size,lod);
}
float4 scene_sample_software(uint image_word,float2 uv,uint state,bool srgb,uint2 size,float lod) {
 let format=scene_source[image_word+SCENE_IMAGE_FORMAT];
 let first=image_word+SCENE_IMAGE_TEXELS;
 var linearValue=(state&SAMPLER_MAG_LINEAR)!=0u;
 var upper_texels=first;
 var upper_size=size;
 var lower_texels=first;
 var lower_size=size;
 var blend=0.;
 var steps=1u;
 if (lod>0.) {
  linearValue=(state&SAMPLER_MIN_LINEAR)!=0u;
  var chain=scene_source[image_word+SCENE_IMAGE_DATA_CHAIN];
  if (srgb) {
   chain=scene_source[image_word+SCENE_IMAGE_COLOR_CHAIN];
  }
  var mip=sampler_mip_filter(state);
  if (ray_hdr_enabled && format==SCENE_IMAGE_HDR) {
   mip=SAMPLER_MIP_LINEAR;
  }
  var last=0u;
  if (chain!=0u && mip!=SAMPLER_MIP_NONE) {
   last=min(scene_source[image_word+SCENE_IMAGE_LEVELS],SCENE_IMAGE_MOST_LEVELS)-1u;
  }
  if (last>0u) {
   let clamped=min(lod,float(last));
   if (mip==SAMPLER_MIP_NEAREST) {
    let level=min(uint(max(ceil(clamped+.5)-1.,0.)),last);
    upper_texels=scene_level_texels(image_word,size,format,chain,level);
    upper_size=scene_level_size(size,level);
   } else {
    let upper=min(uint(floor(clamped)),last);
    let lower=min(upper+1u,last);
    upper_texels=scene_level_texels(image_word,size,format,chain,upper);
    upper_size=scene_level_size(size,upper);
    if (lower!=upper) {
     // The level below follows it in the chain; level 1 starts the chain.
     lower_texels=upper_texels+scene_level_words(size,format,upper);
     if (upper==0u) {
      lower_texels=image_word+chain;
     }
     lower_size=scene_level_size(size,lower);
     blend=clamped-float(upper);
     steps=2u;
    }
   }
  }
 }
 var above=float4(0.);
 var below=float4(0.);
 for (var step=0u;step<steps;step++) {
  let texels=select(step!=0u, lower_texels, upper_texels);
  let at=select(step!=0u, lower_size, upper_size);
  let sampleValue=scene_sample_level(texels,at,format,uv,state,linearValue || (ray_hdr_enabled && format==SCENE_IMAGE_HDR),srgb);
  if (step==0u) {
   above=sampleValue;
  } else {
   below=sampleValue;
  }
 }
 if (steps==1u) {
  return above;
 }
 return lerp(above,below,blend);
}
// Image `image_word` at `uv` at a ray hit whose cone covers `footprint` of
// its UV square (scene_sample_texture), as map binding `slot`
// (MATERIAL_SLOT_*) of a record whose map_samplers are `samplers` samples
// it.
float4 scene_sample_map(uint4 samplers,uint image_word,uint slot,float2 uv,bool srgb,float footprint) {
 return scene_sample_texture(image_word,uv,material_map_sampler(samplers,slot),srgb,footprint);
}
// Map binding `slot`'s transform of the material whose record is at word
// `at`.
MapUv scene_map_uv_rows(uint at,uint slot) {
 let rows=at+SCENE_MATERIAL_MAP_UVS+slot*SCENE_MAP_UV_WORDS;
 return MapUv(scene_v3(rows+SCENE_MAP_UV_U),scene_v3(rows+SCENE_MAP_UV_V));
}
// Whether map binding `slot` of a record whose map_uv_bits are `bits`
// samples the second UV set, and whether through a transform.
bool scene_map_on_uv1(uint bits,uint slot) {
 return (bits&(1u<<slot))!=0u;
}
bool scene_map_transformed(uint bits,uint slot) {
 return (bits&(1u<<(slot+MAP_UV_TRANSFORMED_SHIFT)))!=0u;
}
// Where map binding `slot` (MATERIAL_SLOT_*) of `material` samples at a
// point whose first and second UV sets are `uv` and `uv1`: its set, through
// its transform, read from the record only where its bit is set. Ray hits'
// one resolution, as material_map_uv is raster's
// (specs/sgl3d-architecture.md, Material map coordinates).
float2 scene_map_uv(SceneMaterial material,uint slot,float2 uv,float2 uv1) {
 let bits=material.values.map_uv_bits;
 var coordinates=uv;
 if (scene_map_on_uv1(bits,slot)) {
  coordinates=uv1;
 }
 if (scene_map_transformed(bits,slot)) {
  coordinates=map_uv_transform(scene_map_uv_rows(material.word,slot),coordinates);
 }
 return coordinates;
}
// The second UV set at `hit`, from its triangle: what scene_decode_hit
// leaves zero where none of the record's first sixteen map bindings samples
// it, for a map binding past them that does.
float2 scene_hit_uv1(SceneHit hit) {
 let mesh=scene_instance_mesh(hit.instance_id)+hit.mesh_id*SCENE_MESH_WORDS;
 let triangle=scene_triangle(mesh,hit.primitive_id);
 let b=float3(1.-hit.barycentrics.x-hit.barycentrics.y,hit.barycentrics);
 return scene_vertex_uv1(mesh,triangle.x)*b.x+scene_vertex_uv1(mesh,triangle.y)*b.y+scene_vertex_uv1(mesh,triangle.z)*b.z;
}
// Where map binding `slot` of `material`, one past the record's sixteen
// (MATERIAL_FIRST_MORE_SLOT on), samples at a point whose first and second
// UV sets are `uv` and `uv1`, as the record's word for those bindings
// `word` (material_more_map_*) says: scene_map_uv's twin for them.
float2 scene_more_map_uv(SceneMaterial material,uint word,uint slot,float2 uv,float2 uv1) {
 var coordinates=uv;
 if (material_more_map_on_uv1(word,slot)) {
  coordinates=uv1;
 }
 if (material_more_map_transformed(word,slot)) {
  coordinates=map_uv_transform(scene_map_uv_rows(material.word,slot),coordinates);
 }
 return coordinates;
}
// The record's word of `material`'s map bindings past its sixteen, which
// only their samples read.
uint scene_material_more_maps(SceneMaterial material) {
 return scene_source[material.word+SCENE_MATERIAL_MORE_MAPS];
}
// What the map bindings past the record's sixteen read at a hit, once for
// all of them: the record's word for them, and the hit's second UV set where
// one of them samples it, scene_decode_hit's where one of the first sixteen
// does too, else from the triangle (scene_hit_uv1).
struct SceneMoreMaps {
 uint word;
 float2 uv1;
};
SceneMoreMaps scene_hit_more_maps(SceneHit hit,SceneMaterial material) {
 let word=scene_material_more_maps(material);
 var uv1=hit.uv1;
 let first_sixteen=(material.values.map_uv_bits&((1u<<MAP_UV_TRANSFORMED_SHIFT)-1u))!=0u;
 if ((word&((1u<<MATERIAL_MORE_MAPS_TRANSFORMED_SHIFT)-1u))!=0u && !first_sixteen) {
  uv1=scene_hit_uv1(hit);
 }
 return SceneMoreMaps(word,uv1);
}
// Image `image_word` at a hit whose first UV set is `uv` as map binding
// `slot` of `material`, one past the record's sixteen, samples it: at its
// set and transform (scene_more_map_uv) in its sampler state, from `more`
// (scene_hit_more_maps), where the ray's cone covers `footprint` of its UV
// square; scene_map_uv's and scene_sample_map's twin for those bindings.
float4 scene_sample_more_map(SceneMoreMaps more,float2 uv,SceneMaterial material,uint image_word,uint slot,bool srgb,float footprint) {
 return scene_sample_texture(image_word,scene_more_map_uv(material,more.word,slot,uv,more.uv1),material_more_map_sampler(more.word,slot),srgb,footprint);
}
// A ray hit's base colour, where its first and second UV sets are `uv` and
// `uv1`, with vertex colour `color`: the material's base times the vertex
// colour and its base map at its binding's coordinates, where the ray's
// cone covers `footprint` of the map's UV square (0: level 0).
float4 scene_base_color(SceneMaterial material,float2 uv,float2 uv1,float4 color,float footprint) {
 return material.values.base*color*scene_sample_map(material.values.map_samplers,material.textures[SCENE_TEXTURE_BASE],MATERIAL_SLOT_BASE,scene_map_uv(material,MATERIAL_SLOT_BASE,uv,uv1),true,footprint);
}
// The rectangle the packed UVs of the mesh whose record is at `mesh` span
// (min in xy, extent in zw).
float4 scene_mesh_uv_rect(uint mesh) {
 return scene_v4(mesh+SCENE_MESH_UV_RECT);
}
// The packed vertex (packed_vertex.wgsl) whose record starts at word `at`,
// field by field; its UV across its mesh's rectangle `rect`.
float3 scene_vertex_position(uint at) {
 return scene_v3(at+PACKED_VERTEX_POSITION);
}
PackedFrame scene_vertex_frame(uint at) {
 return packed_vertex_frame(scene_source[at+PACKED_VERTEX_FRAME],scene_source[at+PACKED_VERTEX_FRAME_HANDED]);
}
float2 scene_vertex_uv(uint at,float4 rect) {
 return packed_vertex_uv(scene_source[at+PACKED_VERTEX_UV],rect);
}
float4 scene_vertex_color(uint at) {
 return packed_vertex_color(scene_source[at+PACKED_VERTEX_COLOR]);
}
// Vertex `vertex`'s second UV set of the mesh whose record is at `mesh`:
// zero for a mesh without one.
float2 scene_vertex_uv1(uint mesh,uint vertex) {
 let at=scene_source[mesh+SCENE_MESH_UV1];
 if (at==0u) {
  return float2(0.);
 }
 return packed_vertex_uv(scene_source[at+SCENE_UV1_VERTICES+vertex],scene_v4(at+SCENE_UV1_RECT));
}
// Vertex `vertex`'s shader data of the mesh whose record is at `mesh`: zero
// for a mesh without any.
float4 scene_vertex_shader_data(uint mesh,uint vertex) {
 let data=scene_source[mesh+SCENE_MESH_SHADER_DATA];
 if (data==0u) {
  return float4(0.);
 }
 return scene_v4(data+vertex*SCENE_SHADER_DATA_WORDS);
}
// The record words of vertex `vertex` of the mesh whose record is at `mesh`.
uint scene_vertex_word(uint mesh,uint vertex) {
 return scene_source[mesh+SCENE_MESH_VERTICES]+vertex*PACKED_VERTEX_WORDS;
}
uint3 scene_triangle_at(uint indices) {
 return uint3(scene_source[indices],scene_source[indices+1u],scene_source[indices+2u]);
}
// The vertices of triangle `primitive` of the mesh whose record is at `mesh`.
uint3 scene_triangle(uint mesh,uint primitive) {
 return scene_triangle_at(scene_source[mesh+SCENE_MESH_INDICES]+primitive*3u);
}
uint3 scene_vertex_words(uint mesh,uint primitive) {
 let triangle=scene_triangle(mesh,primitive);
 return uint3(scene_vertex_word(mesh,triangle.x),scene_vertex_word(mesh,triangle.y),scene_vertex_word(mesh,triangle.z));
}
// Vertex `vertex` of the mesh whose record is at `mesh` as a deforming
// instance deforms it (deformation.wgsl): its position in the slot that
// starts at word `slot`, one of its object record's position slots, and
// its normal and tangent among the normals that start at word `normals`.
uint scene_deformed_vertex(uint mesh,uint vertex) {
 return scene_source[mesh+SCENE_MESH_FIRST_VERTEX]+vertex;
}
float3 scene_deformed_position(uint slot,uint mesh,uint vertex) {
 return scene_v3(slot+scene_deformed_vertex(mesh,vertex)*DEFORMED_POSITION_WORDS);
}
PackedFrame scene_deformed_frame(uint normals,uint mesh,uint vertex) {
 let at=normals+scene_deformed_vertex(mesh,vertex)*DEFORMED_NORMAL_WORDS;
 return PackedFrame(scene_v3(at),scene_v4(at+DEFORMED_TANGENT));
}
float3 scene_ray_v3(uint at) {
 return float3(asfloat(scene_instances[at]),asfloat(scene_instances[at+1u]),asfloat(scene_instances[at+2u]));
}
float4 scene_ray_v4(uint at) {
 return float4(asfloat(scene_instances[at]),asfloat(scene_instances[at+1u]),asfloat(scene_instances[at+2u]),asfloat(scene_instances[at+3u]));
}
float3 scene_ray_deformed_position(uint slot,uint mesh,uint vertex) {
 return scene_ray_v3(slot+scene_deformed_vertex(mesh,vertex)*DEFORMED_POSITION_WORDS);
}
PackedFrame scene_ray_deformed_frame(uint normals,uint mesh,uint vertex) {
 let at=normals+scene_deformed_vertex(mesh,vertex)*DEFORMED_NORMAL_WORDS;
 return PackedFrame(scene_ray_v3(at),scene_ray_v4(at+DEFORMED_TANGENT));
}
// Vertex `vertex` of the mesh whose record is at `mesh` as hardware rays trace
// instance `index`: its retained ray-snapshot position when present, else its
// current deformed slot, else its packed rest position.
float3 scene_traced_position(uint index,uint mesh,uint vertex) {
 let deformed=objects[index].deformed_positions;
 if (deformed!=0u) {
  let snap=scene_instances[scene_instance_word(index)+SCENE_INSTANCE_BVH_ROOT];
  if (snap!=0u) {
   return scene_ray_deformed_position(snap,mesh,vertex);
  }
  return scene_deformed_position(deformed,mesh,vertex);
 }
 return scene_vertex_position(scene_vertex_word(mesh,vertex));
}
// Vertex `vertex` of the mesh whose record is at `mesh` as instance `index`
// shows it this frame, as the pulled passes read it: deformed when the
// instance deforms (its object record's deformed slot), else its packed
// rest position and frame. Deformation leaves its UVs and colour unchanged.
float3 scene_shown_position(uint index,uint mesh,uint vertex) {
 let deformed=objects[index].deformed_positions;
 if (deformed!=0u) {
  return scene_deformed_position(deformed,mesh,vertex);
 }
 return scene_vertex_position(scene_vertex_word(mesh,vertex));
}
PackedFrame scene_shown_frame(uint index,uint mesh,uint vertex) {
 if (objects[index].deformed_positions!=0u) {
  return scene_deformed_frame(objects[index].deformed_normals,mesh,vertex);
 }
 return scene_vertex_frame(scene_vertex_word(mesh,vertex));
}
// The texture coordinates of triangle `vertices` of a mesh whose UVs span
// `rect`, and its colour, at barycentrics `b`, as a hit's shading and the
// masked any-hit test read them.
float2 scene_interpolated_uv(float4 rect,uint3 vertices,float3 b) {
 return scene_vertex_uv(vertices.x,rect)*b.x+scene_vertex_uv(vertices.y,rect)*b.y+scene_vertex_uv(vertices.z,rect)*b.z;
}
// The second UV set of triangle `triangle`, its vertices' indices, of the
// mesh whose record is at `mesh`, at barycentrics `b`.
float2 scene_interpolated_uv1(uint mesh,uint3 triangle,float3 b) {
 return scene_vertex_uv1(mesh,triangle.x)*b.x+scene_vertex_uv1(mesh,triangle.y)*b.y+scene_vertex_uv1(mesh,triangle.z)*b.z;
}
// A triangle's position derivatives along a UV set, from its edges `dp1`
// and `dp2` and the set's along them, `duv1` and `duv2`; zero where the
// set does not span the triangle.
MapUvFrame scene_uv_frame(float3 dp1,float3 dp2,float2 duv1,float2 duv2) {
 let determinant=duv1.x*duv2.y-duv1.y*duv2.x;
 if (abs(determinant)>1e-12) {
  return MapUvFrame((dp1*duv2.y-dp2*duv1.y)/determinant,(dp2*duv1.x-dp1*duv2.x)/determinant);
 }
 return MapUvFrame(float3(0.),float3(0.));
}
float4 scene_interpolated_color(uint3 vertices,float3 b) {
 return scene_vertex_color(vertices.x)*b.x+scene_vertex_color(vertices.y)*b.y+scene_vertex_color(vertices.z)*b.z;
}
float3 scene_world_geometric(float4x4 normal_matrix,float3 positions[3]) {
 let e1=positions[1]-positions[0];
 let e2=positions[2]-positions[0];
 // Preserve the authored front side under mirrored instances, as raster does.
 return normalize((mul(float4(cross(e1,e2),0.),normal_matrix)).xyz);
}
// Lifts a surface point `position` along unit `normal` by a scale-adaptive
// offset so rays clear f32 rounding on the receiver's plane. Ports NVIDIA
// Falcor 759aad0's computeRayOrigin (Source/Falcor/Utils/Geometry/
// GeometryHelpers.slang; BSD-3-Clause, ../../LICENSE-falcor.txt), Wächter and
// Binder (Ray Tracing Gems, ch. 6).
float3 scene_offset_ray_origin(float3 position,float3 normal,float f_scale,float i_scale) {
 let origin=1./16.;
 // Per-component integer offset to the bit representation of the position.
 let i_off=int3(normal*i_scale);
 let i_pos=asfloat(asint(position)+select(position<float3(0.), -i_off, i_off));
 // A small fixed offset near the origin, the scaled one elsewhere.
 let f_off=normal*f_scale;
 return select(abs(position)<float3(origin), position+f_off, i_pos);
}
struct SceneReceiverPlane {
 float3 normal;
 float3 pointValue;
};
// A raster ID holds the instance plus one and the triangle's first index
// word, not a mesh ID. In prepare_model the first section table immediately
// follows the mesh records, and index ranges increase in mesh order.
// Binary search halves even a full u32 address space in 32 steps (AR-12).
static const uint SCENE_RECEIVER_SEARCH_STEPS=32u;
SceneReceiverPlane scene_receiver_plane(uint2 receiver) {
 if (receiver.x==0u) { return SceneReceiverPlane(float3(0.),float3(0.)); }
 let index=receiver.x-1u;
 let first=scene_instance_mesh(index);
 var lo=0u;
 var hi=(scene_source[first+SCENE_MESH_SECTIONS]-first)/SCENE_MESH_WORDS;
 for(var step=0u;step<SCENE_RECEIVER_SEARCH_STEPS;step++) {
  if (hi-lo<=1u) { break; }
  let mid=(lo+hi)/2u;
  if (scene_source[first+mid*SCENE_MESH_WORDS+SCENE_MESH_INDICES]<=receiver.y) {
   lo=mid;
  } else {
   hi=mid;
  }
 }
 if (hi-lo!=1u) { return SceneReceiverPlane(float3(0.),float3(0.)); }
 // The receiver uses the current pose, even if a hit would use a
 // retained deformation snapshot or the portable BVH omits it.
 let mesh=first+lo*SCENE_MESH_WORDS;
 let t=scene_triangle_at(receiver.y);
 float3 positions[3]={scene_shown_position(index,mesh,t.x),
                     scene_shown_position(index,mesh,t.y),
                     scene_shown_position(index,mesh,t.z)};
 let e1=positions[1]-positions[0];
 let e2=positions[2]-positions[0];
 let raw=(mul(float4(cross(e1,e2),0.),transpose(scene_instance_inverse(index)))).xyz;
 let len_sq=dot(raw,raw);
 if (!(len_sq>0.)) { return SceneReceiverPlane(float3(0.),float3(0.)); }
 let pointValue=(mul(float4(positions[0],1.),objects[index].model)).xyz;
 return SceneReceiverPlane(raw*rsqrt(len_sq),pointValue);
}
struct SceneRay {
 float4 origin;
 float4 direction;
};
// A traversal's hit: whether it hit, the instance's index, the mesh and the
// triangle; its distance and barycentrics.
struct RawSceneHit {
 uint4 intersection;
 float4 coords;
};
// A triangle's vertices, whose tangents a hit interpolates.
static const uint SCENE_TRIANGLE_VERTICES=3u;
// Geometry of an accepted hit, portable or hardware. Keep the addresses and
// positions used for facing so shading can continue without fetching them again.
struct SceneHitGeometry {
 uint3 id; // instance, mesh, primitive
 float distance; uint material_word; bool front_face; float3 geometric_normal;
 uint mesh; uint3 triangle; uint3 vertices;
 float3 positions[3]; float4x4 normal_matrix;
};
SceneHitGeometry scene_hit_geometry(RawSceneHit raw,float3 direction) {
 let id=raw.intersection.yzw;
 let index=id.x;
 let normal_matrix=transpose(scene_instance_inverse(index));
 let mesh=scene_instance_mesh(index)+id.y*SCENE_MESH_WORDS;
 let triangle=scene_triangle(mesh,id.z);
 let vbase=scene_source[mesh+SCENE_MESH_VERTICES];
 let vertices=uint3(vbase+triangle.x*PACKED_VERTEX_WORDS,vbase+triangle.y*PACKED_VERTEX_WORDS,vbase+triangle.z*PACKED_VERTEX_WORDS);
 let deformed=objects[index].deformed_positions;
 float3 positions[3] = {};
 if (deformed!=0u) {
  let snap=scene_instances[scene_instance_word(index)+SCENE_INSTANCE_BVH_ROOT];
  if (snap!=0u) {
   positions={scene_ray_deformed_position(snap,mesh,triangle.x),scene_ray_deformed_position(snap,mesh,triangle.y),scene_ray_deformed_position(snap,mesh,triangle.z)};
  } else {
   positions={scene_deformed_position(deformed,mesh,triangle.x),scene_deformed_position(deformed,mesh,triangle.y),scene_deformed_position(deformed,mesh,triangle.z)};
  }
 } else {
  positions={scene_vertex_position(vertices.x),scene_vertex_position(vertices.y),scene_vertex_position(vertices.z)};
 }
 let geometric=scene_world_geometric(normal_matrix,positions);
 return SceneHitGeometry(id,raw.coords.x,scene_source[mesh+SCENE_MESH_MATERIAL_WORD],dot(geometric,direction)<0.,geometric,
  mesh,triangle,vertices,positions,normal_matrix);
}
SceneHit scene_decode_hit(RawSceneHit raw,float3 origin,float3 direction) {
 if (raw.intersection.x==0u) {
  return SceneHit();
 }
 return scene_complete_hit(scene_hit_geometry(raw,direction),raw.coords.yz,origin,direction);
}
SceneHit scene_complete_hit(SceneHitGeometry hit,float2 barycentrics,float3 origin,float3 direction) {
 let index=hit.id.x;
 let world=objects[index].model;
 let normal_matrix=hit.normal_matrix;
 let mesh=hit.mesh;
 let triangle=hit.triangle;
 let vertices=hit.vertices;
 let positions=hit.positions;
 PackedFrame frames[3] = {};
 if (objects[index].deformed_positions!=0u) {
  let snap=scene_instances[scene_instance_word(index)+SCENE_INSTANCE_RAY_NORMALS];
  if (snap!=0u) {
   frames={scene_ray_deformed_frame(snap,mesh,triangle.x),scene_ray_deformed_frame(snap,mesh,triangle.y),scene_ray_deformed_frame(snap,mesh,triangle.z)};
  } else {
   let normals=objects[index].deformed_normals;
   frames={scene_deformed_frame(normals,mesh,triangle.x),scene_deformed_frame(normals,mesh,triangle.y),scene_deformed_frame(normals,mesh,triangle.z)};
  }
 } else {
  frames={scene_vertex_frame(vertices.x),scene_vertex_frame(vertices.y),scene_vertex_frame(vertices.z)};
 }
 let b=float3(1.-barycentrics.x-barycentrics.y,barycentrics);
 let rect=scene_mesh_uv_rect(mesh);
 let uv0=scene_vertex_uv(vertices.x,rect);
 let uv1=scene_vertex_uv(vertices.y,rect);
 let uv2=scene_vertex_uv(vertices.z,rect);
 let n=frames[0].normal*b.x+frames[1].normal*b.y+frames[2].normal*b.z;
 SceneHit result = {};
 result.hit=true;
 result.distance=hit.distance;
 // Reconstruct from the ACTUAL offset query origin, never the receiver position.
 result.position=origin+direction*hit.distance;
 result.geometric_normal=hit.geometric_normal;
 result.front_face=hit.front_face;
 result.normal=normalize((mul(float4(n,0.),normal_matrix)).xyz);
 // Match raster: transform and orthogonalize each authored vertex frame before
 // interpolation, then reorthogonalize the interpolated tangent at shading.
 var tangent=float4(0.);
 for(var k=0u;k<SCENE_TRIANGLE_VERTICES;k++) {
  let authored=frames[k].tangent;
  let vertex_n=normalize((mul(float4(frames[k].normal,0.),normal_matrix)).xyz);
  let transformed=(mul(float4(authored.xyz,0.),world)).xyz;
  let projected=transformed-vertex_n*dot(vertex_n,transformed);
  let direction=select(dot(projected,projected)>0., normalize(projected), float3(0.));
  tangent+=float4(direction,authored.w)*b[k];
 }
 tangent.w*=select(dot(world[0].xyz,cross(world[1].xyz,world[2].xyz))<0., -1., 1.);
 result.authored_tangent=tangent;
 if (!result.front_face) {
  result.normal=-result.normal;
 }
 result.uv=uv0*b.x+uv1*b.y+uv2*b.z;
 result.color=scene_interpolated_color(vertices,b);
 result.instance_id=index;
 result.instance_flags=objects[index].flags;
 result.mesh_id=hit.id.y;
 result.primitive_id=hit.id.z;
 result.material_word=hit.material_word;
 result.barycentrics=barycentrics;
 let dp1=(mul(float4(positions[1]-positions[0],0.),world)).xyz;
 let dp2=(mul(float4(positions[2]-positions[0],0.),world)).xyz;
 let first=scene_uv_frame(dp1,dp2,uv1-uv0,uv2-uv0);
 result.tangent=first.du;
 result.bitangent=first.dv;
 // Its second UV set, where a map binding of its material samples it.
 if ((scene_source[result.material_word+SCENE_MATERIAL_MAP_UV_BITS]&((1u<<MAP_UV_TRANSFORMED_SHIFT)-1u))!=0u) {
  let a=scene_vertex_uv1(mesh,triangle.x);
  let c=scene_vertex_uv1(mesh,triangle.y);
  let d=scene_vertex_uv1(mesh,triangle.z);
  result.uv1=a*b.x+c*b.y+d*b.z;
  let second=scene_uv_frame(dp1,dp2,c-a,d-a);
  result.tangent1=second.du;
  result.bitangent1=second.dv;
 }
 return result;
}

uint2 scene_texture_size(uint image_word) {
 if (image_word==0u) {
  return uint2(1u);
 }
 return scene_image_size(image_word);
}

// HDR images supply absolute radiance, ordinary images modulate the factor.
float3 ray_mapped_emission(SceneMaterial material,float3 texel) {
 let image=material.textures[SCENE_TEXTURE_EMISSION];
 if (ray_hdr_enabled && image!=0u && scene_source[image+SCENE_IMAGE_FORMAT]==SCENE_IMAGE_HDR) {
  return texel;
 }
 return material.values.emission*texel;
}

// A light may represent the emission of one fixture while another
// instance of that same model supplies its own. Both still block rays.
bool ray_emits_into_gi(uint material_flags,uint instance_flags) {
 return (material_flags&MATERIAL_EMITS_INTO_GI)!=0u && (instance_flags&OBJECT_NO_GI_EMISSION)==0u;
}
