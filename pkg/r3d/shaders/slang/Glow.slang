// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "FogParameters.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "BindUnlit.slang"
#include "SoftFade.slang"
#ifdef SGL_WET
#include "Pbr.slang"
#include "SceneColor.slang"
#include "WaterOptics.slang"
#include "WaterFog.slang"
#else
#include "FrameFog.slang"
#endif
#include "TemporalMasks.slang"
#include "GlowContext.slang"
#include "Finite.slang"
#include "SceneColor.slang"
#include "GlowCommon.slang"

#ifdef SGL_GAME
#include "GameColor.slang"
#include "Game.slang"
[[vk::binding(0, 2)]] ConstantBuffer<GlowParams> glow_params;
float4 glow_shade(float4 color,GlowContext ctx) {
 let rgba=glow_fragment(color,ctx,glow_params);
 return float4(game_radiance(rgba.rgb),glow_coverage(rgba.a));
}
#else
float4 glow_shade(float4 color,GlowContext ctx) {return color;}
#endif
