// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "ProbeSampling.slang"

// Prepared maps already contain the cosine convolution. Project its six
// axes with the current map rotation, applying intensity at the receiver.
struct MapRotation { float4 yaw; };
[[vk::binding(0, 0)]] Texture2DArray<float4> environment_map;
[[vk::binding(1, 0)]] SamplerState environment_sampler;
[[vk::binding(2, 0)]] ConstantBuffer<MapRotation> rotation;
[[vk::binding(3, 0)]] RWStructuredBuffer<float4> axes;
[shader("compute")]
[numthreads(6,1,1)]
void map_axes(uint f : SV_GroupIndex) {
 var n=float3(0.);
 n[f/2u]=select(f%2u!=0u, -1., 1.);
 let d=pmrem_direction(n,rotation.yaw.x);
 axes[f]=float4(pmrem_sample(environment_map,environment_sampler,d,1.),0.);
}
