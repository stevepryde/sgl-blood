// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include "SceneRayReduce.slang"

[shader("compute")]
[numthreads(1,1,1)]
void reduce_rays(uint3 group : SV_GroupID,uint3 grid : SV_GroupThreadID) {
#ifdef SGL_NATIVE_SPIRV
 grid=dispatch_grid();
#endif
 scene_sum_costs(group.y*grid.x+group.x,0u);
}
