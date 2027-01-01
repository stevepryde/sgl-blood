// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#ifdef SGL_GAME
#include <sgl/color_space.slang>
#include <sgl/sky_layer.slang>
#include "Game.slang"

struct SkyLayerFrame {
 float3 sun_dir;
 float time;
 float phase;
};
[[vk::binding(0, 1)]] ConstantBuffer<SkyLayerFrame> sgl_layer_frame;
[[vk::binding(1, 1)]] ConstantBuffer<SkyLayerParams> sgl_layer_params;

float3 sky_radiance(float3 base,float3 direction) {
 let ctx=SkyLayerContext(direction,sgl_layer_frame.sun_dir,sgl_layer_frame.time,sgl_layer_frame.phase);
 return game_radiance(sky_layer(base,ctx,sgl_layer_params));
}
#else
float3 sky_radiance(float3 base,float3 direction) {return base;}
#endif
