// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
float4 scene_v4(uint at) {
 return float4(scene_v3(at),scene_f32(at+3u));
}
// The rectangle the packed UVs of the mesh whose record is at `mesh` span
// (min in xy, extent in zw).
float4 scene_mesh_uv_rect(uint mesh) {
 return scene_v4(mesh+SCENE_MESH_UV_RECT);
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
PackedFrame scene_deformed_frame(uint normals,uint mesh,uint vertex) {
 let at=normals+scene_deformed_vertex(mesh,vertex)*DEFORMED_NORMAL_WORDS;
 return PackedFrame(scene_v3(at),scene_v4(at+DEFORMED_TANGENT));
}

static const uint SCENE_MESH_UV_RECT=4u;
static const uint SCENE_MESH_SHADER_DATA=10u;
static const uint SCENE_MESH_UV1=11u;
// A mesh's second UV set: the rectangle its packed UVs span (min in xy,
// extent in zw), then a word a vertex, packed as its first set's is
// (packed_vertex_uv).
static const uint SCENE_UV1_RECT=0u;
static const uint SCENE_UV1_VERTICES=4u;
// A vertex's shader data: four f32 words.
static const uint SCENE_SHADER_DATA_WORDS=4u;
