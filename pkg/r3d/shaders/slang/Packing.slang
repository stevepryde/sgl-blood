// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
uint packHalf2(float2 v) {
    uint2 h = f32tof16(v);
    return h.x | (h.y << 16u);
}
float2 unpackHalf2(uint bits) {
    return f16tof32(uint2(bits & 65535u, bits >> 16u));
}
uint pack4x8snorm(float4 value) {
    uint4 b = uint4(int4(floor(0.5 + 127.0 * clamp(value,-1.0,1.0)))) & 255u;
    return b.x | (b.y << 8u) | (b.z << 16u) | (b.w << 24u);
}
float4 unpack4x8snorm(uint word) {
    int4 b = int4(uint4(word) << uint4(24,16,8,0)) >> 24;
    return max(float4(b) / 127.0, -1.0);
}
