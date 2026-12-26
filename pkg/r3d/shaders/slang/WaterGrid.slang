// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
static const uint MAX_IMPULSES=12u; // One uniform slot. The host refuses longer lists.
struct WaterStep {
    uint2 start;
    uint2 end;
    uint side;
    uint count;
    uint masked;
    uint foam;
    float spacing;
    float depth;
    float dt;
    float decay;
    float bound;
    float gravity;
    uint pad1;
    uint pad2;
    float4 impulses[MAX_IMPULSES];
};
[[vk::binding(0, 0)]] ConstantBuffer<WaterStep> step_data;
[[vk::binding(3, 0)]] StructuredBuffer<uint> obstacles;

uint index_of(uint2 p) {
    return p.x+p.y*step_data.side;
}

bool closed(uint2 p) {
    if (any(p>=uint2(step_data.side))) { return true; }
    let i=index_of(p);
    return step_data.masked!=0u && (obstacles[i/32u] & (1u<<(i%32u)))!=0u;
}
