// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Nonindexed vertex pulling preserves the authored indexed triangle stream.
// The flat key is written by the same raster invocation as source radiance.
// A deforming instance's position, normal and tangent are its deformed ones
// (its object record's deformed_positions), and its position in the last
// submitted frame is the one motion is measured from: pipelines that draw deforming
// instances (view::pipelines::Variant) read them, a pipeline constant, so
// those of rigid ones do not branch on it.
[[vk::constant_id(123)]] const bool deformed_vertices = false;
struct PulledSceneVertex {
 float3 position; float3 previous_position; float3 normal; float2 uv; float4 color; uint2 source_id; float4 tangent; float4 shader_data; float2 uv1;
};
// A GPU-built draw's vertex past its instance's triangles: a fixed finite
// point outside the clip volume on every side (x, y, and depth past w),
// where Bevy 9d12036's meshlet raster emits a NaN
// (crates/bevy_pbr/src/meshlet/visibility_buffer_hardware_raster.wesl
// 31-54, 69-83), which WGSL leaves indeterminate and Metal's fast math may
// fold. A triangle past the count has all three vertices there, so it has
// no area either.
static const float4 SCENE_DUMMY_CLIP=float4(2.,2.,2.,1.);
// Whether draw vertex `vertex` of `drawn` lies past its triangles.
bool drawn_dummy(DrawInstance drawn,uint vertex) {
 return vertex>=drawn.triangles*3u;
}
// Vertex `vertex_index`'s position of the mesh whose record is at `mesh`,
// as the instance whose object record is at index `object` shows it: its
// deformed position this frame where it deforms.
float3 scene_pulled_position(uint object,uint mesh,uint vertex_index) {
 if (deformed_vertices) {
  return scene_deformed_position(raster_object(object).deformed_positions,mesh,vertex_index);
 }
 return scene_vertex_position(scene_vertex_word(mesh,vertex_index));
}
// Vertex `index` of the drawn mesh whose record is at `mesh`, as the instance
// whose object record is at index `object` shows it. Its source identity is
// that index plus one, and its primitive's first index word.
PulledSceneVertex scene_source_vertex(uint object,uint mesh,uint index) {
 let vertex_index=scene_pulled_vertex(mesh,index);
 let vertex=scene_vertex_word(mesh,vertex_index);
 let position=scene_pulled_position(object,mesh,vertex_index);
 let primitive=scene_source[mesh+SCENE_MESH_INDICES]+(index/3u)*3u;
 var pulled=PulledSceneVertex(position,position,float3(0.),scene_vertex_uv(vertex,scene_mesh_uv_rect(mesh)),scene_vertex_color(vertex),
  uint2(object+1u,primitive),float4(0.),scene_vertex_shader_data(mesh,vertex_index),float2(0.));
 // Its second UV set, read only for a material with a map on it.
 if (material_uv1_enabled) {
  pulled.uv1=scene_vertex_uv1(mesh,vertex_index);
 }
 // A deforming instance's frame is its deformed one, so its rest frame is
 // decoded only for rigid ones.
 PackedFrame frame = {};
 if (deformed_vertices) {
  pulled.previous_position=scene_deformed_position(raster_object(object).previous_positions,mesh,vertex_index);
  frame=scene_deformed_frame(raster_object(object).deformed_normals,mesh,vertex_index);
 } else {
  frame=scene_vertex_frame(vertex);
 }
 pulled.normal=frame.normal;
 pulled.tangent=frame.tangent;
 return pulled;
}
