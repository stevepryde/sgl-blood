// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Depth.slang"
#include "SceneColor.slang"
#include "Finite.slang"
#include "SceneColorFilter.slang"
#include "DepthOfFieldCommon.slang"

void reduce_tile(uint index,uint depth,uint largest,uint smallest) {
 let z=WaveActiveMin(depth);
 let hi=WaveActiveMax(largest);
 let lo=WaveActiveMin(smallest);
 if (index==WaveReadLaneFirst(index)) {
  dof_tile_min_depth.min(z);
  dof_tile_max_coc.max(hi);
  dof_tile_min_coc.min(lo);
 }
}
