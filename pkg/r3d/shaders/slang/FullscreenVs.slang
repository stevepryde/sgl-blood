// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The full-screen triangle's vertex entry point, for passes that need
// nothing else of their vertices.
[shader("vertex")]
float4 fullscreen_vs(uint id : SV_VertexID) : SV_Position {
 return fullscreen_position(fullscreen_corner(id));
}
