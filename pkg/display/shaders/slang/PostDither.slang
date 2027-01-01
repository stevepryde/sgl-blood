// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The output's deband dither and transfer, which every pass that writes
// the output shares: the tone map's final passes (tone_map.wgsl) and SMAA's
// blend where it is the last pass (smaa/smaa.wgsl).
//
// Ports Bevy 9d12036's DebandDither::Enabled
// (crates/bevy_core_pipeline/src/tonemapping.wesl screen_space_dither, after
// Vlachos 2015, "Advanced VR Rendering", slide 49, and its use in
// tonemapping/tonemapping_frag.wesl), MIT OR Apache-2.0
// (../../LICENSE-bevy.txt). Changes: it dithers the output, not the
// tone-mapped target, so diagnostics capture the undithered scene and the
// copy from it dithers as the direct path does; and in the exact sRGB
// encoding, not a 2.2 power (D-117), which for an attachment that encodes
// sRGB itself is linear colour stepped by the encoding's own slope
// (srgb_step, D-175).

// Bevy's screen_space_dither: up to half an 8-bit step either way per
// channel, from the output pixel's position.
float3 screen_space_dither(float2 frag_coord) {
 var dither=float3(dot(float2(171.,231.),frag_coord));
 dither=frac(dither/float3(103.,71.,97.));
 return (dither-.5)/255.;
}
// Whether the output stores what is written, so its colour is written
// sRGB-encoded (post::Output): a pipeline constant of the
// pipelines that write the output.
[[vk::constant_id(6)]] const bool OUTPUT_ENCODES_SRGB = false;
// How far linear `color` moves per unit of its sRGB encoding: the
// derivative of the sRGB transfer function's decode (IEC 61966-2-1) at it,
// 1 / 12.92 in the linear toe and (2.4 / 1.055) c^(1.4 / 2.4) above, since
// the encoding there is 1.055 c^(1 / 2.4) - 0.055.
float3 srgb_step(float3 color) {
 return select(color<=float3(.0031308), float3(1./12.92), float3(2.4/1.055)*pow(color,float3(1.4/2.4)));
}
// Display-referred `color` as the output takes it, dithered at the output
// pixel `frag_coord` as Bevy's tonemapping_frag.wesl does, against banding
// where it quantizes to 8 bits: in the sRGB encoding written here where the
// output stores what is written (OUTPUT_ENCODES_SRGB), as sgl-2d's blit
// encodes for such a surface; else linear, moved by the dither's share of
// the encoding's step there (srgb_step), which is the dither in the sRGB
// encoding its attachment then performs: exactly in the toe, where the
// encoding is linear, and within a hundredth of a code above it, half a
// step's curvature. Bevy dithers in a 2.2 power approximation of the
// encoding, a fifth to two thirds as far in the dark toe (D-117); encoding,
// dithering and decoding here instead took two powers a channel where this
// takes one (D-175).
float3 dither(float3 color,float2 frag_coord) {
 let linearValue=max(color,float3(0.));
 let noise=screen_space_dither(frag_coord);
 if (OUTPUT_ENCODES_SRGB) {
  return linear_to_srgb(linearValue)+noise;
 }
 return max(linearValue+noise*srgb_step(linearValue),float3(0.));
}
// Display-referred `color` written to the output pixel `frag_coord` as the
// tone-mapped target's copy writes it: rounded through half floats as the
// RGBA16F target holds them (within one 8-bit code of it; WGSL leaves the
// conversion's rounding open), then dithered, without an otherwise
// redundant full-resolution image.
#ifdef SGL_NATIVE_SPIRV
#include <sgl/packing.slang>
#endif
float4 present_rounded(float3 color,float2 frag_coord) {
#ifdef SGL_NATIVE_SPIRV
 let rg=unpackHalf2(packHalf2(color.rg));
 let ba=unpackHalf2(packHalf2(float2(color.b,1.)));
#else
 let rg=f16tof32(f32tof16(color.rg));
 let ba=f16tof32(f32tof16(float2(color.b,1.)));
#endif
 return float4(dither(float3(rg,ba.x),frag_coord),ba.y);
}
