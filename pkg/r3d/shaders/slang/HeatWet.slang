// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "HeatBase.slang"

[[vk::binding(3, 0)]] [format("rg32f")] RWTexture2D<float4> water_span;
// Signed water interval: a negative exit marks total internal reflection at -interval.y.
bool heat_water_allows(int2 pixel, float depth) {
 let interval=water_span[pixel].xy;
 return !(interval.y<0. && depth> -interval.y);
}
bool heat_water_tap_allows(int2 pixel, int2 tap, float depth) {
 let here=water_span[pixel].xy;
 let there=water_span[tap].xy;
 if ((here.y<0.) != (there.y<0.)) { return false; }
 return !(there.y<0. && depth> -there.y);
}
