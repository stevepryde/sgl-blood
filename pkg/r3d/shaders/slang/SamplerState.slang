// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A material map's sampler state (asset::Sampler), one byte of the record's
// map_samplers: U's wrap mode in bits 0-1 and V's in 2-3, linear
// magnification and minification at 16 and 32, and the mipmap filter in
// bits 6-7. Rust owner: shading::samplers, which encodes it.

static const uint SAMPLER_WRAP_MIRRORED_REPEAT=1u;
static const uint SAMPLER_WRAP_CLAMP_TO_EDGE=2u;
static const uint SAMPLER_MAG_LINEAR=16u;
static const uint SAMPLER_MIN_LINEAR=32u;
static const uint SAMPLER_MIP_SHIFT=6u;
static const uint SAMPLER_MIP_NONE=0u;
static const uint SAMPLER_MIP_NEAREST=1u;

// State `state`'s wrap mode along `axis`, 0 for U and 1 for V.
uint sampler_wrap_mode(uint state,uint axis) {
 return (state>>(axis*2u))&3u;
}
uint sampler_mip_filter(uint state) {
 return (state>>SAMPLER_MIP_SHIFT)&3u;
}
// The four texels a linear filter blends at `p`, in texels (Vulkan, Texel
// Linear Filtering): the first's coordinate, the others one step along
// each axis, and the share of the second along each axis.
struct SamplerLinear {
 int2 texel;
 float2 weight;
};
SamplerLinear sampler_linear(float2 p) {
 let q=p-.5;
 return SamplerLinear(int2(floor(q)),q-floor(q));
}
// Texel `p` of a level `size` texels long, wrapped by `mode` (glTF 2.0
// 3.8.4, the Vulkan specification's wrapping operation): repeated, repeated
// with every other copy mirrored, or clamped to the edge. The one wrap
// formula of the shader-sampled maps and ray hits.
int sampler_wrap(int p,int size,uint mode) {
 if (mode==SAMPLER_WRAP_CLAMP_TO_EDGE) {
  return clamp(p,0,size-1);
 }
 if (mode==SAMPLER_WRAP_MIRRORED_REPEAT) {
  let q=((p%(size*2))+size*2)%(size*2);
  return min(q,size*2-1-q);
 }
 return ((p%size)+size)%size;
}

static const uint SAMPLER_MIP_LINEAR=2u;
