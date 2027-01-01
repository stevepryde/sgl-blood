// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>

// Rec. 709 luminance of linear RGB.
float luminance(float3 color) {
 return dot(color,float3(.2126,.7152,.0722));
}

// sRGB's transfer function (IEC 61966-2-1), each way. shading::srgb encodes
// and decodes on the CPU.
// The linear colour of sRGB-encoded `value`.
float3 srgb_to_linear(float3 value) {
 return select(value<=float3(.04045), value/12.92, pow((value+float3(.055))/1.055,float3(2.4)));
}
// The sRGB encoding of linear `value`, at least 0.
float3 linear_to_srgb(float3 value) {
 return select(value<=float3(.0031308), value*12.92, 1.055*pow(value,float3(1./2.4))-.055);
}

// Whether a value is neither infinite nor NaN, judged by its exponent bits:
// a comparison such as abs(v)<=f32::MAX or v==v is one a compiler under fast
// math (Metal's default, which wgpu-hal leaves) may assume true of every
// value and fold away.
static const uint FINITE_EXPONENT_BITS=0x7f800000u;
bool finite(float value) {
 return (asuint(value)&FINITE_EXPONENT_BITS)!=FINITE_EXPONENT_BITS;
}
// Whether no component of `value` is infinite or NaN. A narrower vector
// passes its components with finite padding, e.g. vec4(v,0.).
bool all_finite(float4 value) {
 let exponent=asuint(value)&uint4(FINITE_EXPONENT_BITS);
 return all(exponent!=uint4(FINITE_EXPONENT_BITS));
}

// The scene colour as the passes after composition read it: motion blur,
// post and the transmission copy here, TAA and FSR through their own ports'
// clamps; and as composition (reflection source completion) reads the lit
// colour and the ambient light within it, which hold +infinity alike. The
// composed frame is RGBA16F radiance with no upper bound where it is
// written, so a texel holds +infinity where radiance passed binary16's range
// on a backend that rounds overflow to infinity (#464).
// Read through finite_scene_color, it is binary16's largest finite value,
// as Metal stores that overflow and as FSR2's PrepareRgb and sgl-post-fx's
// SampleCurrColor (DFX-46) read their input. Every finite RGBA16F value
// reads unchanged. The bound is for infinity alone: a NaN texel is a defect
// of whatever wrote it, which no single value would correct, and WGSL
// leaves min of NaN undefined, so it is not mapped to anything here.
static const float SCENE_COLOR_MAX=65504.;
float4 finite_scene_color(float4 color) {
 return min(color,float4(SCENE_COLOR_MAX));
}

// A linear sampler's filtered read of the scene colour, within
// scene_color.wgsl's bound, for the passes that filter the completed frame:
// post (stages/post/inputs.wgsl) and depth of field's prefilter
// (stages/depth_of_field.wgsl).
//
// The edge-clamping linear sampler's bilinear filter of `input` at `uv`,
// `offset` texels across, with every texel read through finite_scene_color:
// the hardware filter of a texel of +infinity gives infinity or NaN before
// any bound can act, so a filtered read of the completed scene whose result
// is not finite, which only an infinite or NaN texel makes it, is taken
// again through this. A NaN texel, outside the scene colour contract
// (scene_color.wgsl), may still read as NaN.
float4 bounded_filter(Texture2D<float4> input,float2 uv,int2 offset) {
 let size=int2(textureDimensions(input));
 let position=uv*float2(size)-.5+float2(offset);
 let corner=floor(position);
 let weight=position-corner;
 // The sampler clamps to the edge.
 let low=clamp(int2(corner),int2(0),size-1);
 let high=clamp(int2(corner)+1,int2(0),size-1);
 let top=lerp(
  finite_scene_color(input[low]),
  finite_scene_color(input[int2(high.x,low.y)]),
  weight.x);
 let bottom=lerp(
  finite_scene_color(input[int2(low.x,high.y)]),
  finite_scene_color(input[high]),
  weight.x);
 return lerp(top,bottom,weight.y);
}
// `sampled`, the linear sampler's filter of `input` at `uv`, `offset`
// texels across, where it is finite, as it is wherever the footprint is
// finite, so a finite scene reads exactly as sampled; else
// bounded_filter's.
float4 finite_filtered(Texture2D<float4> input,float4 sampled,float2 uv,int2 offset) {
 if (all_finite(sampled)) {
  return sampled;
 }
 return bounded_filter(input,uv,offset);
}

// Game callbacks can return arbitrary floats. Zero each non-finite channel
// before clamping to the range of the scene's half-float targets.
float3 sgl_game_radiance(float3 rgb) {
 let bits=asuint(rgb);
 let valid=(bits&FINITE_EXPONENT_BITS)!=FINITE_EXPONENT_BITS;
 return clamp(asfloat(select(valid,bits,uint3(0u))),0.,SCENE_COLOR_MAX);
}
float3 game_radiance(float3 rgb) { return sgl_game_radiance(rgb); }
