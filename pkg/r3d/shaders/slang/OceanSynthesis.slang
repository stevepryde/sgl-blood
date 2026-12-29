// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Directional displacement and two-for-one real transforms after Wicked
// Engine 4323a33, WickedEngine/wiOcean.cpp and shaders/oceanSimulatorCS.hlsl
// (MIT, ../../LICENSE-wicked.txt). Radix-2 inverse transform in workgroup
// memory. Four complex lanes carry all eight real fields, including exact
// spatial derivatives. The first axis writes transposed rows.
static const uint SIDE = 64u;
static const uint MODES = 16u;
static const uint STAGES = 6u;



struct Pair {
    float4 real;
    float4 imag;
};
[[vk::binding(0, 0)]] StructuredBuffer<float4> modes;
[[vk::binding(1, 0)]] RWStructuredBuffer<Pair> rows;
// OceanSurface starts with three 16-byte header lanes followed by
// displacement and gradient pairs. Leave the host header untouched.
[[vk::binding(2, 0)]] RWStructuredBuffer<float4> surface;
groupshared Pair line[SIDE];

Pair spectrum(uint2 index, uint band) {
    let signedValue = int2((index + SIDE/2u) % SIDE) - int(SIDE/2u);
    if (any(abs(signedValue) >= int2(int(MODES/2u)))) {
        return Pair();
    }
    let start = band * MODES * MODES;
    let a = uint2(signedValue + int(MODES)) % MODES;
    let b = (MODES - a) % MODES;
    let plus = modes[start + a.y*MODES + a.x];
    let minus = modes[start + b.y*MODES + b.x];
    let k = plus.zw - minus.zw;
    if (all(k == float2(0))) {
        return Pair();
    }
    let h = 0.5 * (plus.xy + minus.xy * float2(1., -1.));
    let d = normalize(k);
    // h+iDx, Dz+iHx, Hz+iDxx, Dxz+iDzz. At -k the height
    // coefficient is conjugated, odd multipliers change sign.
    let re = float4(1.-d.x, -k.x, 0., -k.x*d.y);
    let im = float4(0., d.y, k.y-k.x*d.x, -k.y*d.y);
    return Pair(h.x*re - h.y*im, h.y*re + h.x*im);
}

void transform(uint lane, Pair a, Pair b) {
    line[reversebits(lane) >> (32u-STAGES)] = a;
    line[reversebits(lane+SIDE/2u) >> (32u-STAGES)] = b;
    // Exactly log2(SIDE) butterflies per lane. No data-dependent walk.
    for (var stage=0u; stage<STAGES; stage++) {
        GroupMemoryBarrierWithGroupSync();
        let half_span = 1u << stage;
        let offset = lane % half_span;
        let left = 2u*lane-offset;
        let right = left+half_span;
        let angle = 3.14159265359 * float(offset)/float(half_span);
        let even = line[left];
        let odd = line[right];
        let re = cos(angle)*odd.real - sin(angle)*odd.imag;
        let im = sin(angle)*odd.real + cos(angle)*odd.imag;
        line[left] = Pair(even.real+re, even.imag+im);
        line[right] = Pair(even.real-re, even.imag-im);
    }
    GroupMemoryBarrierWithGroupSync();
}

[shader("compute")]
[numthreads(32,1,1)]
void horizontal(uint3 group : SV_GroupID, uint lane : SV_GroupIndex) {
    let other = lane + SIDE/2u;
    transform(lane, spectrum(uint2(lane,group.x),group.y), spectrum(uint2(other,group.x),group.y));
    let base = group.y*SIDE*SIDE+group.x;
    rows[base+lane*SIDE] = line[lane];
    rows[base+other*SIDE] = line[other];
}

void publish(uint index, Pair v) {
    surface[3u+2u*index] = float4(v.imag.x, v.real.x, v.real.y, v.imag.y);
    surface[4u+2u*index] =
                                     float4(v.real.z, v.imag.z, v.real.w, v.imag.w);
}

[shader("compute")]
[numthreads(32,1,1)]
void vertical(uint3 group : SV_GroupID, uint lane : SV_GroupIndex) {
    let base = group.y*SIDE*SIDE;
    let row = base+group.x*SIDE+lane;
    let other = lane+SIDE/2u;
    transform(lane, rows[row], rows[row+SIDE/2u]);
    publish(base+lane*SIDE+group.x,line[lane]);
    publish(base+other*SIDE+group.x,line[other]);
}
