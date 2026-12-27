// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
struct EffectContext {
 float2 uv;
 float2 pixel;
 float2 size;
 float view_depth;
 float distance;
 float3 ray;
 float exposure;
 float3 eye;
 float time;
 float phase;
 float3 sun_dir;
 float3 sun_color;
};
