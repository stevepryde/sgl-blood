// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The same packed rest stream and context as the current raster evaluation.
struct SglRayJob {
 float4x4 model;
 float4 instance;
 float time;
 float phase;
 uint mesh;
 uint vertices;
 uint count;
 uint triangles;
 uint table;
 float bound;
};
[[vk::binding(0, 0)]] ConstantBuffer<SglRayJob> sgl_job;
[[vk::binding(1, 0)]] RWStructuredBuffer<uint> sgl_words;

float3 sgl_point(uint at) {
 return asfloat(uint3(sgl_words[at],sgl_words[at+1u],sgl_words[at+2u]));
}
