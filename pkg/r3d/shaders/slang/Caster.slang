// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Shadow casters: depth-only passes for the directional cascades and the
// local-light shadow atlas's faces, each instance of a draw at its own object
// record's pose (DrawInstance). A CPU-built list's casters (a local-light
// face's, a probe capture's cascades) draw indexed positions of the drawn
// mesh or of a deforming instance's deformed vertices (CasterVertex); a
// GPU-built cascade's pull theirs by the draw instance's mesh, first index
// and triangles, as source_vs pulls the camera's: the index from the scene
// source and the position from the positions slab its set binds as group 3
// (bind_caster_positions.wgsl), the slab the CPU-built casters draw from,
// at the draw instance's first vertex, or a deforming instance's deformed
// one. Each cascade and face is a view; its draw list holds only the
// frame's visibility groups, and each draw's cull selects the side its
// material and pose cast (draw_list::Population::cull, and a GPU-built
// set's variant). Every caster vertex is placed by the material's vertex
// function (material_shader.wgsl) as the camera's are, from its position
// and the rest of its vertex in the scene source; without a shader that is
// its position, and the rest is read by nothing.
// Whether this caster pipeline's material has a custom shader whose vertex
// function may move or alter vertices: a pipeline constant (view::pipelines),
// so plain casters skip loading unused normals, tangents, UVs, colours and
// shader data from the scene source.
[[vk::constant_id(101)]] const bool caster_has_shader = false;
// Anchor both inputs at zero. Otherwise Slang shifts the struct's member
// locations 1..5 up by one or moves the unassigned position to slot 6.
#if defined(SGL_NATIVE_SPIRV) || defined(SGL_NATIVE_METAL)
#define INDEXED_BASE [[vk::location(0)]]
#else
#define INDEXED_BASE
#endif
float4 caster_clip(float3 position,DrawInstance drawn) {
 return mul(object_world_point(drawn.object,position),view.view_projection);
}
// Vertex `vertex_index` of the mesh `drawn` names at `position`, its slab's
// or a deforming instance's deformed one, with its deformed frame where the
// instance deforms, as the material's vertex function places it.
MaterialVertex caster_vertex(float3 position,DrawInstance drawn,uint vertex_index) {
 let vertex=scene_vertex_word(drawn.mesh,vertex_index);
 PackedFrame frame = {};
 if ((raster_object(drawn.object).flags&OBJECT_DEFORMING)!=0u) {
  frame=scene_deformed_frame(raster_object(drawn.object).deformed_normals,drawn.mesh,vertex_index);
 } else {
  frame=scene_vertex_frame(vertex);
 }
 let rest=MaterialVertex(position,frame.normal,frame.tangent,scene_vertex_uv(vertex,scene_mesh_uv_rect(drawn.mesh)),scene_vertex_color(vertex),scene_vertex_shader_data(drawn.mesh,vertex_index),float4(0.));
 return material_shaded_vertex(drawn.object,rest,false);
}
// An indexed draw's vertex `index` at `position`: its vertex index is
// `index` less the draw's base vertex.
float4 indexed_caster_clip(float3 position,DrawInstance drawn,uint index) {
 if (!caster_has_shader) {
  return caster_clip(position,drawn);
 }
 return caster_clip(caster_vertex(position,drawn,index-drawn.first_vertex).position,drawn);
}
[shader("vertex")]
RasterPosition shadow_vs(INDEXED_BASE float3 position : TEXCOORD0,INDEXED_BASE DrawInstance drawn,uint index : SV_VertexID) SGL_POSITION_SEMANTIC {
 return RasterPosition(indexed_caster_clip(position,drawn,index));
}
// A GPU-built cascade's caster: draw vertex `vertex` of the section `drawn`
// names, or a dummy past its triangles.
float4 pulled_caster_clip(DrawInstance drawn,uint vertex) {
 if (drawn_dummy(drawn,vertex)) {
  return SCENE_DUMMY_CLIP;
 }
 let vertex_index=scene_pulled_vertex(drawn.mesh,drawn_index(drawn,vertex));
 let position=pulled_caster_position(drawn,vertex_index);
 if (!caster_has_shader) {
  return caster_clip(position,drawn);
 }
 return caster_clip(caster_vertex(position,drawn,vertex_index).position,drawn);
}
[shader("vertex")]
RasterPosition shadow_pulled_vs(uint vertex : SV_VertexID,DrawInstance drawn) SGL_POSITION_SEMANTIC {
 return RasterPosition(pulled_caster_clip(drawn,vertex));
}
// A paired draw's slot `slot` of the section `drawn` names (CULL_PAIRED in
// culling.wgsl): its draw vertex, the corner of the section it stands for.
// Pair slot / 4's slots are its corners a, b, c and d, as PAIRED_INDICES
// (shading::culling) draws them, (a, b, c) then (a, c, d): its triangles'
// first three corners and the second's last, which a paired section's
// second triangle names after a and c. A lone last triangle's d is its a,
// so the pattern's second triangle, (a, c, a), has no area; past the
// section's triangles the slots are dummies'.
uint paired_corner(DrawInstance drawn,uint slot) {
 let pair=slot/4u;
 let corner=slot%4u;
 if (corner==3u && 2u*pair+1u>=drawn.triangles) {
  return pair*6u;
 }
 return pair*6u+select(corner==3u, 5u, corner);
}
[shader("vertex")]
RasterPosition shadow_paired_vs(uint slot : SV_VertexID,DrawInstance drawn) SGL_POSITION_SEMANTIC {
 return RasterPosition(pulled_caster_clip(drawn,paired_corner(drawn,slot)));
}
// A directional cascade's caster where the device lacks DEPTH_CLIP_CONTROL:
// Bevy 9d12036's UNCLIPPED_DEPTH_ORTHO_EMULATION
// (crates/bevy_pbr/src/prepass/prepass.wesl), MIT OR Apache-2.0
// (../../LICENSE-bevy.txt). The vertex's depth is clamped to the near plane so
// that a caster between the light and the cascade is not clipped, and the
// fragment writes the depth it had, which the orthographic projection
// interpolates linearly. Changed: the fragment clamps it to the near plane's
// depth as unclipped depth does, rather than leaving that to the viewport.
struct UnclippedCaster {
 SGL_INVARIANT float4 position : SV_Position;
 float unclipped_depth : TEXCOORD0;
};
UnclippedCaster unclipped_caster(float4 clip) {
 UnclippedCaster outValue = {};
 outValue.position=clip;
 outValue.unclipped_depth=outValue.position.z;
 outValue.position.z=min(outValue.position.z,1.0);
 return outValue;
}
[shader("vertex")]
UnclippedCaster shadow_unclipped_vs(INDEXED_BASE float3 position : TEXCOORD0,INDEXED_BASE DrawInstance drawn,uint index : SV_VertexID) {
 return unclipped_caster(indexed_caster_clip(position,drawn,index));
}
[shader("vertex")]
UnclippedCaster shadow_pulled_unclipped_vs(uint vertex : SV_VertexID,DrawInstance drawn) {
 return unclipped_caster(pulled_caster_clip(drawn,vertex));
}
[shader("vertex")]
UnclippedCaster shadow_paired_unclipped_vs(uint slot : SV_VertexID,DrawInstance drawn) {
 return unclipped_caster(pulled_caster_clip(drawn,paired_corner(drawn,slot)));
}
[shader("fragment")]
float shadow_unclipped_fs(UnclippedCaster inValue) : SV_Depth {
 return min(inValue.unclipped_depth,1.0);
}
// A masked material's casters: the texel coordinates and colour of its base
// alpha (`uv` its base map's UV set, the first or the second, chosen in the
// vertex stage, so its fragment gives it as both sets), pulled from the
// scene source's vertex records of the drawn mesh
// (whose record the draw instance names, at the vertex index less the draw's
// base vertex, as Bevy b56fc29's morph_vertex subtracts
// first_vertex_index), reach the fragment, which
// discards what the material cuts out (material_alpha_discard), as Bevy
// 9d12036's shadow casters of masked materials do (MAY_DISCARD in
// crates/bevy_pbr/src/render/light.rs, prepass_alpha_discard). The unclipped
// variants emulate unclipped depth as shadow_unclipped_vs and
// shadow_unclipped_fs do.
struct MaskedCaster {
 SGL_INVARIANT float4 position : SV_Position;
 float2 uv : TEXCOORD0;
 float alpha : TEXCOORD1;
};
struct MaskedUnclippedCaster {
 SGL_INVARIANT float4 position : SV_Position;
 float2 uv : TEXCOORD0;
 float alpha : TEXCOORD1;
 float unclipped_depth : TEXCOORD2;
};
// Vertex `vertex_index` of the drawn mesh at `position`.
MaskedCaster masked_caster_vertex(float3 position,DrawInstance drawn,uint vertex_index) {
 MaskedCaster outValue = {};
 if (!caster_has_shader) {
  outValue.position=caster_clip(position,drawn);
  let vertex=scene_vertex_word(drawn.mesh,vertex_index);
  if (material_uv1_enabled) {
   outValue.uv=scene_vertex_uv1(drawn.mesh,vertex_index);
  } else {
   outValue.uv=scene_vertex_uv(vertex,scene_mesh_uv_rect(drawn.mesh));
  }
  outValue.alpha=scene_vertex_color(vertex).a*object_override_tint(drawn.object).a;
  return outValue;
 }
 let v=caster_vertex(position,drawn,vertex_index);
 outValue.position=caster_clip(v.position,drawn);
 // The base map's UV set, which its fragment takes through the binding's
 // transform (material_base_color): a plain masked caster's pipelines
 // enable the second set only where its base map samples it
 // (view::pipelines::PipelineKey).
 outValue.uv=v.uv;
 if (material_uv1_enabled) {
  outValue.uv=scene_vertex_uv1(drawn.mesh,vertex_index);
 }
 // Its instance's material override's alpha, which the cut-out takes as
 // the camera's does (raster_material): constant over the instance, so the
 // fragment's interpolated alpha carries it exactly.
 outValue.alpha=v.color.a*object_override_tint(drawn.object).a;
 return outValue;
}
MaskedUnclippedCaster masked_unclipped(MaskedCaster m) {
 return MaskedUnclippedCaster(float4(m.position.xy,min(m.position.z,1.0),m.position.w),m.uv,m.alpha,m.position.z);
}
// An indexed draw's vertex `index`, less the draw's base vertex.
MaskedCaster masked_caster(float3 position,DrawInstance drawn,uint index) {
 return masked_caster_vertex(position,drawn,index-drawn.first_vertex);
}
// A GPU-built cascade's draw vertex `vertex`, or a dummy past its
// triangles.
MaskedCaster pulled_masked_caster(DrawInstance drawn,uint vertex) {
 if (drawn_dummy(drawn,vertex)) {
  MaskedCaster outValue = {};
  outValue.position=SCENE_DUMMY_CLIP;
  return outValue;
 }
 let vertex_index=scene_pulled_vertex(drawn.mesh,drawn_index(drawn,vertex));
 return masked_caster_vertex(pulled_caster_position(drawn,vertex_index),drawn,vertex_index);
}
[shader("vertex")]
MaskedCaster shadow_masked_vs(INDEXED_BASE float3 position : TEXCOORD0,INDEXED_BASE DrawInstance drawn,uint index : SV_VertexID) {
 return masked_caster(position,drawn,index);
}
[shader("vertex")]
MaskedUnclippedCaster shadow_masked_unclipped_vs(INDEXED_BASE float3 position : TEXCOORD0,INDEXED_BASE DrawInstance drawn,uint index : SV_VertexID) {
 return masked_unclipped(masked_caster(position,drawn,index));
}
[shader("vertex")]
MaskedCaster shadow_pulled_masked_vs(uint vertex : SV_VertexID,DrawInstance drawn) {
 return pulled_masked_caster(drawn,vertex);
}
[shader("vertex")]
MaskedUnclippedCaster shadow_pulled_masked_unclipped_vs(uint vertex : SV_VertexID,DrawInstance drawn) {
 return masked_unclipped(pulled_masked_caster(drawn,vertex));
}
[shader("fragment")]
void shadow_masked_fs(MaskedCaster inValue) {
 material_alpha_discard(material_base_color(inValue.uv,inValue.uv,float4(1.,1.,1.,inValue.alpha)).a);
}
[shader("fragment")]
float shadow_masked_unclipped_fs(MaskedUnclippedCaster inValue) : SV_Depth {
 material_alpha_discard(material_base_color(inValue.uv,inValue.uv,float4(1.,1.,1.,inValue.alpha)).a);
 return min(inValue.unclipped_depth,1.0);
}
