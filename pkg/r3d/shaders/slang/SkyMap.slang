// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "ProbeSampling.slang"
#include "LightRecords.slang"
#include "Clusters.slang"
#include "DecalRecords.slang"
#include "BindLit.slang"
#include "Pbr.slang"
#include "Environment.slang"

// Prepared maps already contain the cosine convolution. Project its six
// axes with the current map rotation, applying intensity at the receiver.
[[vk::binding(0, 1)]] RWStructuredBuffer<float4> axes;
[shader("compute")]
[numthreads(6,1,1)]
void map_axes(uint f : SV_GroupIndex) {
 var n=float3(0.);
 n[f/2u]=select(f%2u!=0u, -1., 1.);
 let d=pmrem_direction(n,frame.hemisphere_ground_yaw.w);
 axes[f]=float4(pmrem_sample(environment_map,environment_sampler,d,1.),0.);
}
