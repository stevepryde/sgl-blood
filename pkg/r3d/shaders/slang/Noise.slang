// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Interleaved gradient noise (Jimenez 2014, "Next Generation Post Processing
// in Call of Duty: Advanced Warfare"), varied per frame.
//
// Ports Bevy 9d12036 crates/bevy_pbr/src/render/utils.wesl
// interleaved_gradient_noise, MIT OR Apache-2.0 (../../LICENSE-bevy.txt).
float interleaved_gradient_noise(float2 pixel_coordinates,uint frame) {
 let xy=pixel_coordinates+5.588238*float(frame%64u);
 return frac(52.9829189*frac(0.06711056*xy.x+0.00583715*xy.y));
}
