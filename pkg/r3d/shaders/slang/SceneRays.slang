// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The scene source's bindings and its readers, for ray queries and pulled
// vertices; its layout is scene_source.wgsl's.
[[vk::binding(1, 1)]] StructuredBuffer<uint> scene_source;

float scene_f32(uint at) {
 return asfloat(scene_source[at]);
}

float3 scene_v3(uint at) {
 return float3(scene_f32(at),scene_f32(at+1u),scene_f32(at+2u));
}

// The packed vertex (packed_vertex.wgsl) whose record starts at word `at`,
// field by field; its UV across its mesh's rectangle `rect`.
float3 scene_vertex_position(uint at) {
 return scene_v3(at+PACKED_VERTEX_POSITION);
}

// The record words of vertex `vertex` of the mesh whose record is at `mesh`.
uint scene_vertex_word(uint mesh,uint vertex) {
 return scene_source[mesh+SCENE_MESH_VERTICES]+vertex*PACKED_VERTEX_WORDS;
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

// Vertex `vertex` of the mesh whose record is at `mesh` as instance `index`
// shows it this frame, as the pulled passes read it: deformed when the
// instance deforms (its object record's deformed slot), else its packed
// rest position and frame. Deformation leaves its UVs and colour unchanged.
#ifndef SGL_SCATTER
float3 scene_shown_position(uint index,uint mesh,uint vertex) {
 let deformed=objects[index].deformed_positions;
 if (deformed!=0u) {
  return scene_deformed_position(deformed,mesh,vertex);
 }
 return scene_vertex_position(scene_vertex_word(mesh,vertex));
}
#endif
