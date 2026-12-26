// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The one triangle that covers the viewport, drawn as vertices 0..3 without
// vertex buffers: each vertex's corner in [0, 2] and its clip position.
// fullscreen_vs.wgsl holds the vertex entry point that only draws it.
float2 fullscreen_corner(uint id) {
 return float2(float((id<<1u)&2u),float(id&2u));
}
float4 fullscreen_position(float2 corner) {
 return float4(corner*2.-1.,0.,1.);
}
