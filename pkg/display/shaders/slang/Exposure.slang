// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/color_space.slang>
#include "ExposureCommon.slang"

void flush_run(uint index,uint bank,uint bin,uint weight) {
 if (weight>0u) { histogram_shared[bank+bin].add(weight); }
}
