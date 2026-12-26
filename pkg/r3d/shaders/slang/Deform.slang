// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
[[vk::binding(0, 7)]] StructuredBuffer<uint> sgl_sizes;
#include "SceneSource.slang"
#include "PackedVertex.slang"
#include "Deformation.slang"
#include "NormalTransform.slang"

// The deform stage: morphs and skins every deforming mesh of the frame in
// one dispatch, one vertex per invocation, each workgroup 64 vertices of
// one mesh, from its model's vertex records into the instance's deformed
// positions, normals and tangents in the scene source, which every
// geometry pass then reads. A workgroup finds its mesh's record by a binary
// search over the records' first workgroups, so the meshes need no barrier
// between them, where a dispatch a mesh on the shared read-write source
// took one each.
//
// Ported from Bevy 9d12036, MIT OR Apache-2.0 (../../LICENSE-bevy.txt):
// morph_vertex (crates/bevy_pbr/src/render/mesh.wesl, with morph.wesl's
// targets), and skin_model and skin_normals
// (crates/bevy_pbr/src/render/skinning.wesl) with mesh_tangent_local_to_world
// (mesh_functions.wesl). Changed: run once per frame in compute rather than
// in every pass's vertex shader, as Wicked Engine 4323a33's skinningCS.hlsl
// (MIT, ../../LICENSE-wicked.txt) runs them; the result stays in the model's
// space, which the instance's pose then places; a tangent keeps its
// handedness, which the pose's mirroring flips later. A skinned normal takes
// the skin's cofactor (cofactor_normal): Bevy's inverse transpose
// (inverse_transpose_3x3m) is the cofactor over the determinant, whose
// division makes a skin with an axis scaled to zero NaN, and whose sign,
// rounding noise in such a skin, flips a mirrored skin's normal against
// its deformed winding and its kept tangent handedness. Wicked's
// skinningCS.hlsl (163, 170) takes the skin itself, which tilts a normal
// under non-uniform scale.
[[vk::binding(0, 0)]] RWStructuredBuffer<uint> source;

[[vk::binding(1, 0)]] StructuredBuffer<uint> dispatches;
// The invocation's mesh, which its workgroup found.
static DeformDispatch dispatch = {};

float source_f32(uint at) {
 return asfloat(source[at]);
}
float3 source_v3(uint at) {
 return float3(source_f32(at),source_f32(at+1u),source_f32(at+2u));
}
float4 source_v4(uint at) {
 return float4(source_v3(at),source_f32(at+3u));
}
void store_v3(uint at,float3 value) {
 source[at]=asuint(value.x);
 source[at+1u]=asuint(value.y);
 source[at+2u]=asuint(value.z);
}
void store_v4(uint at,float4 value) {
 store_v3(at,value.xyz);
 source[at+3u]=asuint(value.w);
}
float4x4 joint_matrix(uint joint) {
 let at=dispatch.joints+joint*JOINT_WORDS;
 return float4x4(source_v4(at),source_v4(at+4u),source_v4(at+8u),source_v4(at+12u));
}
// Bevy's skin_model: the weighted sum of the vertex's joint matrices.
float4x4 skin_model(uint vertex_index) {
 let influence=dispatch.influences+vertex_index*INFLUENCE_WORDS;
 let joints=uint4(source[influence],source[influence+1u],source[influence+2u],source[influence+3u]);
 let weights=source_v4(influence+INFLUENCE_WEIGHTS);
 return weights.x*joint_matrix(joints.x)
  +weights.y*joint_matrix(joints.y)
  +weights.z*joint_matrix(joints.z)
  +weights.w*joint_matrix(joints.w);
}
// Bevy's skin_normals, guarded: a normal whose plane the skin collapses to a
// line or a point keeps its unskinned direction rather than normalising zero
// to NaN, which shading would spread.
float3 skin_normals(float4x4 model,float3 normal) {
 let skinned=cofactor_normal(model,normal);
 return select(dot(skinned,skinned)>0., normalize(skinned), normal);
}
// Past 65 535 workgroups a dispatch wraps into rows of `workgroups.x`
// (`dispatch_side`); a direct dispatch's `num_workgroups` holds on DX12.
[shader("compute")]
[numthreads(64,1,1)]
void deform(uint3 group_id : SV_GroupID,uint local : SV_GroupIndex) {
 let group=group_id.y*min(dispatches[1],65535u)+group_id.x;
 let count=min(dispatches[0],dispatchesCount());
 if (group>=dispatches[1]||count==0u) {
  return;
 }
 // The last record whose first workgroup is at or before this one: the
 // records' first workgroups ascend. Uniform across the workgroup.
 var low=0u;
 var high=count;
 for (var step=0u; step<DEFORM_SEARCH_STEPS&&high-low>1u; step++) {
  let middle=low+(high-low)/2u;
  if (dispatches[2+10*middle+9]<=group) {
   low=middle;
  } else {
   high=middle;
  }
 }
 let at = 2u + 10u * low;
 dispatch=DeformDispatch(dispatches[at+0],dispatches[at+1],dispatches[at+2],dispatches[at+3],dispatches[at+4],dispatches[at+5],dispatches[at+6],dispatches[at+7],dispatches[at+8],dispatches[at+9]);
 let vertex_index=(group-dispatch.first_workgroup)*64u+local;
 if (group<dispatch.first_workgroup||vertex_index>=dispatch.vertex_count) {
  return;
 }
 let vertex=dispatch.vertices+vertex_index*PACKED_VERTEX_WORDS;
 var position=source_v3(vertex+PACKED_VERTEX_POSITION);
 let frame=packed_vertex_frame(source[vertex+PACKED_VERTEX_FRAME],source[vertex+PACKED_VERTEX_FRAME_HANDED]);
 var normal=frame.normal;
 var tangent=frame.tangent;
 // Bevy's morph_vertex: each target's displacement at its weight.
 let deltas=dispatch.morph_targets+dispatch.morph_target_count;
 // At most a mesh's most targets, their weight offsets within the source,
 // so the loop ends whatever the count says (AR-12).
 let length=sourceCount();
 let targets=min(min(dispatch.morph_target_count,DEFORM_MOST_MORPH_TARGETS),select(dispatch.morph_targets<length, length-dispatch.morph_targets, 0u));
 for (var morph=0u; morph<targets; morph++) {
  let weight=source_f32(dispatch.weights+source[dispatch.morph_targets+morph]);
  if (weight==0.) {
   continue;
  }
  let delta=deltas+(morph*dispatch.vertex_count+vertex_index)*MORPH_DELTA_WORDS;
  position+=weight*source_v3(delta);
  normal+=weight*source_v3(delta+MORPH_DELTA_NORMAL);
  tangent+=float4(weight*source_v3(delta+MORPH_DELTA_TANGENT),0.);
 }
 // The morphed normal made unit, as Bevy's mesh_normal_local_to_world and
 // skin_normals normalise it after morph_vertex, so every stored normal is
 // unit (the shader contract's MaterialVertex); morphs that cancel it keep
 // the rest normal rather than storing zero, which shading would normalise
 // to NaN, and the skin then takes that.
 let morphed=dot(normal,normal);
 normal=select(morphed>0., normal*rsqrt(morphed), frame.normal);
 if (dispatch.influences!=0u) {
  let model=skin_model(vertex_index);
  position=(mul(float4(position,1.), model)).xyz;
  normal=skin_normals(model,normal);
  // Bevy guards on the rest tangent, which the packed frame never leaves
  // zero; a tangent the morphs cancel or the skin collapses (a joint scaled
  // to zero) stays zero here instead, keeping its handedness, and shading
  // takes an absent tangent's for it (pbr_tangent_frame).
  let skinned=mul(tangent.xyz,float3x3(model[0].xyz,model[1].xyz,model[2].xyz));
  tangent=float4(select(dot(skinned,skinned)>0., normalize(skinned), float3(0.)),tangent.w);
 }
 store_v3(dispatch.positions+vertex_index*DEFORMED_POSITION_WORDS,position);
 let tangent_frame=dispatch.normals+vertex_index*DEFORMED_NORMAL_WORDS;
 store_v3(tangent_frame,normal);
 store_v4(tangent_frame+DEFORMED_TANGENT,tangent);
}

uint dispatchesCount() {
 __target_switch {
  case metal: return sgl_sizes[0] > 8u ? (sgl_sizes[0] - 8u) / 40u : 0u;
  default:
   uint count, stride;
   dispatches.GetDimensions(count, stride);
   return count > 2u ? (count - 2u) / 10u : 0u;
 }
}

uint sourceCount() {
 __target_switch {
  case metal: return sgl_sizes[1] / 4u;
  default:
   uint count, stride;
   source.GetDimensions(count, stride);
   return count;
 }
}
