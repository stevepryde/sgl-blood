// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>
#include <sgl/color_space.slang>
#include "DepthOfFieldCommon.slang"

void reduce_tile(uint index,uint depth,uint largest,uint smallest) {
 dof_tile_min_depth.min(depth);
 dof_tile_max_coc.max(largest);
 dof_tile_min_coc.min(smallest);
}
