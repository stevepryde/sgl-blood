// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/fullscreen.slang>
#include "FullscreenVs.slang"

// A local-light shadow face's static layer, copied into the frame's atlas
// texel for texel: the two atlases share one layout. Depth textures copy only
// whole, so each face's copy is a draw over its viewport (fullscreen_vs),
// as HDRP blits its cached shadow atlas.
[[vk::binding(0, 0)]] DepthTexture2D static_layers;
[shader("fragment")]
float copy_fs(float4 position : SV_Position) : SV_Depth {
 return static_layers[int2(position.xy)];
}
