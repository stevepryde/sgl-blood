// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A material shader can derive coverage from any surface field. Carry
// the same inputs as the camera raster pass, replacing motion with the
// unclamped depth for devices that emulate unclipped shadow casters.
struct ShadedMaskedCaster {
 SGL_INVARIANT float4 position : SV_Position;
 float2 uv : TEXCOORD0;
 float4 color : TEXCOORD1;
 float unclipped_depth : TEXCOORD2;
 float3 world : TEXCOORD3;
 float3 normal : TEXCOORD4;
 float4 custom : TEXCOORD5;
 nointerpolation uint object : TEXCOORD6;
 nointerpolation float4 instance : TEXCOORD7;
 float4 tangent : TEXCOORD8;
 float2 uv1 : TEXCOORD9;
};
ShadedMaskedCaster shaded_masked_caster_vertex(float3 position,DrawInstance drawn,uint vertex_index) {
 let v=caster_vertex(position,drawn,vertex_index);
 let model=raster_object(drawn.object).model;
 let mirrored=object_mirrored(drawn.object);
 ShadedMaskedCaster o = {};
 o.position=caster_clip(v.position,drawn);
 o.unclipped_depth=o.position.z;
 o.uv=v.uv;
 if (material_uv1_enabled) {
  o.uv1=scene_vertex_uv1(drawn.mesh,vertex_index);
 }
 o.color=v.color;
 o.world=object_world_point(drawn.object,v.position).xyz;
 o.normal=object_normal(model,v.normal,mirrored);
 o.tangent=object_tangent(model,v.tangent,normalize(o.normal),mirrored);
 o.custom=v.custom;
 o.object=drawn.object;
 o.instance=material_instance(drawn.object,false);
 return o;
}
ShadedMaskedCaster pulled_shaded_masked_caster(DrawInstance drawn,uint vertex) {
 if (drawn_dummy(drawn,vertex)) {
  ShadedMaskedCaster o = {};
  o.position=SCENE_DUMMY_CLIP;
  return o;
 }
 let index=scene_pulled_vertex(drawn.mesh,drawn_index(drawn,vertex));
 return shaded_masked_caster_vertex(pulled_caster_position(drawn,index),drawn,index);
}
[shader("vertex")]
ShadedMaskedCaster shadow_shaded_masked_vs(INDEXED_BASE float3 position : TEXCOORD0,INDEXED_BASE DrawInstance drawn,uint index : SV_VertexID) {
 return shaded_masked_caster_vertex(position,drawn,index-drawn.first_vertex);
}
[shader("vertex")]
ShadedMaskedCaster shadow_shaded_masked_unclipped_vs(INDEXED_BASE float3 position : TEXCOORD0,INDEXED_BASE DrawInstance drawn,uint index : SV_VertexID) {
 var o=shaded_masked_caster_vertex(position,drawn,index-drawn.first_vertex);
 o.position.z=min(o.position.z,1.);
 return o;
}
[shader("vertex")]
ShadedMaskedCaster shadow_pulled_shaded_masked_vs(uint vertex : SV_VertexID,DrawInstance drawn) {
 return pulled_shaded_masked_caster(drawn,vertex);
}
[shader("vertex")]
ShadedMaskedCaster shadow_pulled_shaded_masked_unclipped_vs(uint vertex : SV_VertexID,DrawInstance drawn) {
 var o=pulled_shaded_masked_caster(drawn,vertex);
 o.position.z=min(o.position.z,1.);
 return o;
}
#ifdef SGL_SCATTER
[shader("vertex")]
ShadedMaskedCaster scatter_local_shaded_vs(float3 p : TEXCOORD0,uint i : SV_VulkanInstanceID,uint v : SV_VertexID) {
 return shaded_masked_caster_vertex(p,scatter_local(i),v);
}
#endif
float shaded_caster_coverage(ShadedMaskedCaster caster,bool raster_front) {
 Fragment i = {};
 i.clip=caster.position;
 i.world=caster.world;
 i.normal=caster.normal;
 i.tangent=caster.tangent;
 i.uv=caster.uv;
 i.uv1=caster.uv1;
 i.color=caster.color;
 fragment_set_shader_inputs(i,caster.custom,caster.instance,caster.normal);
 i.source_id=uint2(caster.object+1u,0u);
 return raster_material(i,object_front(caster.object,raster_front)).base_color.a;
}
[shader("fragment")]
void shadow_shaded_masked_fs(ShadedMaskedCaster caster,bool front : SV_IsFrontFace) {
 material_alpha_discard(shaded_caster_coverage(caster,front));
}
[shader("fragment")]
float shadow_shaded_masked_unclipped_fs(ShadedMaskedCaster caster,bool front : SV_IsFrontFace) : SV_Depth {
 material_alpha_discard(shaded_caster_coverage(caster,front));
 return min(caster.unclipped_depth,1.);
}
