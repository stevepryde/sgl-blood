// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Finite.slang"
#include "SceneColor.slang"

// Game callbacks can return arbitrary floats. Zero each non-finite channel
// before clamping to the range of the scene's half-float targets.
float3 game_radiance(float3 rgb) {
 let bits=asuint(rgb);
 let valid=(bits&FINITE_EXPONENT_BITS)!=FINITE_EXPONENT_BITS;
 return clamp(asfloat(select(valid,bits,uint3(0u))),0.,SCENE_COLOR_MAX);
}
