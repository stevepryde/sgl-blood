// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/color_space.slang>
#include "RayEmissionContext.slang"
#include "Game.slang"

[[vk::binding(0, 0)]] [format("rgba16f")] WTexture2D<float4> sgl_bake_target;
[[vk::binding(1, 0)]] ConstantBuffer<RayEmissionContext> sgl_bake_context;
[[vk::binding(2, 0)]] ConstantBuffer<RayEmissionParams> sgl_bake_params;

[shader("compute")]
[numthreads(8,8,1)]
void sgl_bake(uint3 id : SV_DispatchThreadID) {
 let extent=textureDimensions(sgl_bake_target);
 if (any(id.xy>=extent)) {return;}
 let uv=(float2(id.xy)+.5)/float2(extent);
 let rgb=ray_emission(uv,sgl_bake_context,sgl_bake_params);
 sgl_bake_target.Store(id.xy,float4(game_radiance(rgb),1.));
}
