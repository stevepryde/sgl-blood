// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>

// Slang port of Godot Engine's
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection_hiz.glsl
// (https://github.com/godotengine/godot, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable), MIT licensed
// (LICENSE-godot.txt). Modified to reduce up to four reversed-Z levels per
// dispatch. Odd parent axes overlap by one texel at EVERY output position.

[[vk::binding(0, 0)]] Texture2D<float4> source;
[[vk::binding(1, 0)]] [format("r32f")] WTexture2D<float4> dest1;
[[vk::binding(2, 0)]] [format("r32f")] WTexture2D<float4> dest2;
[[vk::binding(3, 0)]] [format("r32f")] WTexture2D<float4> dest3;
[[vk::binding(4, 0)]] [format("r32f")] WTexture2D<float4> dest4;

float reduce_source(uint2 p, uint2 size) {
    let b = 2u * p;
    var z = max(source[b].x, source[b + uint2(1,0)].x);
    z = max(z, max(source[b + uint2(0,1)].x, source[b + uint2(1,1)].x));
    if (size.x % 2u != 0u) {
        z = max(z, max(source[b + uint2(2,0)].x, source[b + uint2(2,1)].x));
    }
    if (size.y % 2u != 0u) {
        z = max(z, max(source[b + uint2(0,2)].x, source[b + uint2(1,2)].x));
        if (size.x % 2u != 0u) { z = max(z, source[b + uint2(2,2)].x); }
    }
    return z;
}

[shader("compute")]
[numthreads(8, 8, 1)]
void single(uint3 id : SV_DispatchThreadID) {
    let size = textureDimensions(source);
    if (all(id.xy < size / 2u)) {
        dest1.Store(id.xy, float4(reduce_source(id.xy, size)));
    }
}

// Each group owns 8, 4, 2 and 1 texels per axis. Working back from
// level 4, every odd parent adds one sample after doubling the span.
// Thus each level needs its core plus (size % core) extra texels per
// axis. Only the core is stored. The extra samples stay in this group.
// Disjoint regions of 15x15, 7x7 and 3x3 avoid in-place reduction races.
groupshared float tile[283];

float reduce_tile(uint2 p, uint2 size, uint start, uint stride) {
    let a = start + 2u * (p.y * stride + p.x);
    let b = a + stride;
    var z = max(max(tile[a], tile[a+1u]), max(tile[b], tile[b+1u]));
    if (size.x % 2u != 0u) { z = max(z, max(tile[a+2u], tile[b+2u])); }
    if (size.y % 2u != 0u) {
        let c = b + stride;
        z = max(z, max(tile[c], tile[c+1u]));
        if (size.x % 2u != 0u) { z = max(z, tile[c+2u]); }
    }
    return z;
}

[shader("compute")]
[numthreads(8, 8, 1)]
void main(uint3 group_id : SV_GroupID, uint3 local_id : SV_GroupThreadID) {
    let g = group_id.xy;
    let lane = local_id.xy;
    let size = textureDimensions(source);
    // Floor division gives a zero extent past the last real mip on
    // the shorter axis. No lane writes the padding views.
    let s1 = size / 2u;
    let s2 = size / 4u;
    let s3 = size / 8u;
    let s4 = size / 16u;
    let span = uint2(8) + s1 % 8u;
    for (var y = lane.y; y < span.y; y += 8u) {
        for (var x = lane.x; x < span.x; x += 8u) {
            let p = g * 8u + uint2(x,y);
            if (all(p < s1)) {
                let z = reduce_source(p, size);
                tile[y * 15u + x] = z;
                if (x < 8u && y < 8u) { dest1.Store(p, float4(z)); }
            }
        }
    }
    GroupMemoryBarrierWithGroupSync();
    let p2 = g * 4u + lane;
    if (all(lane < uint2(4) + s2 % 4u) && all(p2 < s2)) {
        let z = reduce_tile(lane, s1, 0u, 15u);
        tile[225u + lane.y * 7u + lane.x] = z;
        if (all(lane < uint2(4))) { dest2.Store(p2, float4(z)); }
    }
    GroupMemoryBarrierWithGroupSync();
    let p3 = g * 2u + lane;
    if (all(lane < uint2(2) + s3 % 2u) && all(p3 < s3)) {
        let z = reduce_tile(lane, s2, 225u, 7u);
        tile[274u + lane.y * 3u + lane.x] = z;
        if (all(lane < uint2(2))) { dest3.Store(p3, float4(z)); }
    }
    GroupMemoryBarrierWithGroupSync();
    if (all(lane == uint2(0)) && all(g < s4)) {
        dest4.Store(g, float4(reduce_tile(lane, s3, 274u, 3u)));
    }
}
