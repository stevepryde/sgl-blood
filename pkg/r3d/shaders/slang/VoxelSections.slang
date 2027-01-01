// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include "RoundEven.slang"
#include "DynamicGi.slang"
#include "VoxelSurface.slang"
#include "VoxelCommon.slang"
#include "RayCommon.slang"

// Each invocation emits one 64-triangle chunk (or two for >64 triangles)
// for this section and brick.
static const uint VOXEL_CULL_WIDTH = 64u;
[shader("compute")]
[numthreads(VOXEL_CULL_WIDTH,1,1)]
void cull_sections(uint3 id : SV_DispatchThreadID) {
 if (id.x>=sections[0]) { return; }
 let s=section_at(id.x);
 let obj=objects[s.object];
 if ((obj.flags&OBJECT_GI_STRUCTURAL)==0u || !scene_accepts_triangle(s.object,s.mesh,0u,uint2(0u))) { return; }
 let section=scene_source[s.mesh+SCENE_MESH_SECTIONS]+s.section*SCENE_SECTION_WORDS;
 let tris=scene_source[section+SCENE_SECTION_TRIANGLES]&~SCENE_SECTION_PAIRED;
 if (tris==0u) { return; }
 // Rest bounds do not enclose animation. Cull those triangles against
 // the brick after reading the current deformation slot instead.
 if (s.displaced==0u && (obj.flags&OBJECT_DEFORMING)==0u) {
  let brick=bricks[id.y];
  let g=grid.cascades[brick.cascade];
  let lo=scene_v3(section+SCENE_SECTION_MIN);
  let hi=scene_v3(section+SCENE_SECTION_MAX);
  let model=obj.model;
  let centre=(mul(float4((lo+hi)*.5,1.),model)).xyz;
  let ext=mul((hi-lo)*.5,float3x3(abs(model[0].xyz),abs(model[1].xyz),abs(model[2].xyz)));
  let delta=abs((centre-g.origin_cell.xyz)/g.origin_cell.w-float3(brick.base)-.5*float(VOXEL_BRICK));
  let reach=ext/g.origin_cell.w+.5*float(VOXEL_BRICK);
  if (any(delta>reach+VOXEL_EPS*(reach+float(asuint(grid.eye_n.w))))) { return; }
 }
 let chunks=select(tris>VOXEL_TRI_GROUP, 2u, 1u);
 let i=jobs[0].add(chunks);
 jobs[2u+2u*(i)].store(id.x);
  jobs[3u+2u*(i)].store(id.y);
 if (chunks>1u) {
  jobs[2u+2u*(i+1u)].store(id.x);
  jobs[3u+2u*(i+1u)].store(id.y|(VOXEL_TRI_GROUP<<8u));
 }
}
