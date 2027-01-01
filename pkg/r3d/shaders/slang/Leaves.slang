// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include <sgl/color_space.slang>
#include "PackedVertex.slang"
#include "SceneSource.slang"
#include "Displace.slang"

[[vk::binding(2, 0)]] RWStructuredBuffer<uint> sgl_tree;
float3 sgl_corner(uint index) {
 return sgl_point(sgl_job.vertices+sgl_words[index]*PACKED_VERTEX_WORDS);
}
void sgl_store(uint at,float3 v) {
 sgl_tree[at]=asuint(v.x);
 sgl_tree[at+1u]=asuint(v.y);
 sgl_tree[at+2u]=asuint(v.z);
}
[shader("compute")]
[numthreads(64,1,1)]
void sgl_leaves(uint3 id : SV_DispatchThreadID,uint3 grid : SV_GroupThreadID) {
#ifdef SGL_NATIVE_SPIRV
 grid=dispatch_grid();
#endif
 let i=id.x+id.y*grid.x*64u;
 if (i>=sgl_job.triangles) {
  return;
 }
 let at=sgl_tree[sgl_job.table+i];
 let index=sgl_words[sgl_job.mesh+SCENE_MESH_INDICES]+3u*i;
 let a=sgl_corner(index);
 sgl_store(at+SCENE_BVH_PRIMITIVE_V0,a);
 sgl_store(at+SCENE_BVH_PRIMITIVE_E1,sgl_corner(index+1u)-a);
 sgl_store(at+SCENE_BVH_PRIMITIVE_E2,sgl_corner(index+2u)-a);
}
