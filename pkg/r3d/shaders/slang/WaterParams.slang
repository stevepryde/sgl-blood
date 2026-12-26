// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
struct WaterProjection {
 float3 origin;
 float extent;
 float3 toward;
 float ior;
 float3 absorption;
 float f0;
 float2 depths;
 uint2 size;
 uint side;
 uint layers;
 uint light;
 uint pad;
};
