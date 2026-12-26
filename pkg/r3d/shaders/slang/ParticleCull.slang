// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "Sprite.slang"
#include "Particles.slang"

// One compacted draw per camera. Test the extent of the largest possible quad
// (params.max_size includes the diagonal for rotating images)
// against each homogeneous clip plane, including an oblique near plane.
[[vk::binding(0, 0)]] ConstantBuffer<View> view;
[[vk::binding(0, 1)]] ConstantBuffer<ParticleParams> params;
[[vk::binding(1, 1)]] StructuredBuffer<uint4> live;
[[vk::binding(2, 1)]] RWStructuredBuffer<uint> visible;
[[vk::binding(3, 1)]] RWStructuredBuffer<Atomic<uint>> draw_args;
[[vk::constant_id(0)]] const uint PARTICLE_LANES = 64u;

[shader("compute")]
[numthreads(64,1,1)]
void particle_cull(uint3 id : SV_DispatchThreadID) {
 if (id.x>=live[0].x) { return; }
 let center=mul(float4(params.origin+readParticle(id.x).position,1.), view.view_projection);
 let axes=sprite_axes(view.view,float3(0.));
 let x=mul(float4(axes.right*params.max_size*0.5,0.), view.view_projection);
 let y=mul(float4(axes.up*params.max_size*0.5,0.), view.view_projection);
 let radius=abs(x)+abs(y);
 let w=center.w+radius.w;
 if (any(abs(center.xy)>float2(w)+radius.xy) || center.z+radius.z<0. || center.z-radius.z>w) { return; }
 visible[draw_args[1].add(1u)]=id.x;
}
