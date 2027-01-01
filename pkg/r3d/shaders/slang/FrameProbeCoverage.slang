// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "FrameProbeStats.slang"
#include <sgl/dimensions.slang>
// Diagnostic only: the primary raster's geometry pixels (nonzero depth) and
// those without a lit primitive identity, with the first such pixel.
[[vk::binding(0, 0)]] DepthTexture2D depth;
[[vk::binding(1, 0)]] Texture2D<uint4> identity;
[shader("compute")]
[numthreads(8,8,1)]
void main(uint3 id : SV_DispatchThreadID) {
 if (any(id.xy>=textureDimensions(depth))) {
  return;
 }
 let p=int2(id.xy);
 let z=depth[p];
 if (z>0.) {
  stats[24].add(1u);
  if (identity[p].x==0u) {
   if (stats[25].add(1u)==0u) {
    stats[26].store(id.x);
    stats[27].store(id.y);
    stats[28].store(asuint(z));
   }
  }
 }
}
