// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/color_space.slang>
#include "ExposureCommon.slang"

void flush_run(uint index,uint bank,uint bin,uint weight) {
 let leader=WaveReadLaneFirst(index);
 let same=bin==WaveReadLaneFirst(bin);
 let combined=WaveActiveSum(select(same, weight, 0u));
 let amount=select(index==leader, combined, select(same, 0u, weight));
 if (amount>0u) { histogram_shared[bank+bin].add(amount); }
}
