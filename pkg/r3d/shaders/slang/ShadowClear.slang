// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
[shader("vertex")]
float4 clear_vs(uint i : SV_VertexID) : SV_Position {
    return float4(float((i & 1u) * 4u) - 1., float((i >> 1u) * 4u) - 1., 0., 1.);
}
