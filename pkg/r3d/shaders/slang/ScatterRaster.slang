// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Ray helpers are unreachable in scatter raster entries. Only the compact
// provider uses binding 0 in these entries.

[[vk::binding(0, 1)]] StructuredBuffer<float4> scatter;
struct ScatterEyes {float4 eyes[2];float3 lo;uint first;float3 hi;uint mesh;};
[[vk::binding(3, 1)]] StructuredBuffer<ScatterEyes> scatter_eyes;

Object raster_object(uint i) {
 Object o = {};
 o.model=scatter_pose(i);
 o.previous_model=o.model;
 o.flags=OBJECT_STATIC|select(i>=asuint(scatter[0].x), OBJECT_MIRRORED, 0u);
 o.override_tint=float4(1.);
 return o;
}

float3 raster_placed(uint i,float3 p,bool previous) {
 return p*scatter_scale(scatter_pose(i)[3].xyz,scatter_eyes[0].eyes[select(previous, 1u, 0u)].xyz);
}
uint2 raster_identity(uint2 id) { return uint2(0); }
