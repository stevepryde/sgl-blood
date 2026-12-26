// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Fullscreen.slang"
#include "SceneColor.slang"
#include "Finite.slang"
#include "SceneColorFilter.slang"
#include "PostInputs.slang"
#include "Luminance.slang"
#include "BloomTent.slang"

// Bloom. Ports Bevy 9d12036 crates/bevy_post_process/src/bloom/bloom.wesl
// (sample_input_13_tap at uniform scale, downsample_first, downsample,
// upsample; its sample_input_3x3_tent is bloom_tent.wgsl), MIT OR Apache-2.0
#include "Fullscreen.slang"
#include "SceneColor.slang"
#include "Finite.slang"
#include "SceneColorFilter.slang"
#include "PostInputs.slang"
#include "Luminance.slang"
#include "BloomTent.slang"

// (../../LICENSE-bevy.txt): its energy-conserving form, without the threshold
// prefilter, over the whole target. References: Jimenez, "Next Generation
// Post Processing in Call of Duty: Advanced Warfare" (SIGGRAPH 2014), and
// LearnOpenGL's "Physically Based Bloom". Changes: the input is a
// parameter, sampled at level 0; luminance is the shared Rec. 709
// `luminance`; the first downsample's Karis average is a weighted average,
// the blocks by their weights over the weights' sum, each weight Karis's of
// its block's mean (karis_block, D-113), where Bevy weighs each block's
// share of the filter and divides by nothing, so a bright frame lost its
// light; its weights and the first downsample's floor take the scene in
// the frame's exposed light, the exposure the tone map applies
// (`exposure`), where Bevy's take the light its camera has exposed; the
// first downsample writes no more than the chain's formats hold
// (BLOOM_MAX); the last upsample, of mip 0 into the completed scene, is
// the tone map's own read of the scene (tone_map.wgsl hdr_scene, by
// `bloom_settings.composite_blend`), not a pass into a target of its own
// (D-175); the completed scene is read within the bound the passes after
// composition read it within (bounded_filter and finite_filtered,
// shading/scene_color_filter.wgsl), where a texel of +infinity would make
// the Karis average NaN.

// The frame's exposure multiplier (`stages::exposure`), which the first
// downsample alone reads.
[[vk::binding(0, 1)]] Texture2D<float4> exposure;
// The first downsample's floor, in exposed light (Bevy's).
static const float BLOOM_FLOOR=.0001;
// The most the first downsample writes: Rg11b10Ufloat's largest finite blue,
// (1 + 31/32) × 2^15, the least of the chain formats' ranges, so the chain
// is finite on a backend that rounds a write past a format's range to
// infinity (#464), which an upsample's blend would make NaN.
static const float BLOOM_MAX=64512.;
// The exposures the first downsample takes the frame's within: outside
// them the floor is past the chain's range either way, and a frame so
// exposed shows nothing but black or white. Within them the weights and
// the floor are finite and positive.
static const float BLOOM_EXPOSURE_MIN=BLOOM_FLOOR/BLOOM_MAX;
static const float BLOOM_EXPOSURE_MAX=BLOOM_MAX/BLOOM_FLOOR;
// A block of the first downsample, the sum of its four samples, as its mean
// by Karis's weight ("Tone mapping", Graphic Rants, 2013), 1 / (1 + luma)
// of the mean's luminance in exposed light, with the weight in w. Blocks
// summed by the filter's weights and divided by their w are Karis's
// weighted average, as Filament ef1a133 normalises its own
// (bloomDownsample2x.mat): a block far brighter than the others counts for
// little, and equal blocks give themselves.
float4 karis_block(float3 sum,float exposed) {
 let mean=sum*.25;
 return float4(mean,1.)/(1.+max(luminance(mean),0.)*exposed);
}
// A tap of sample_input_13_tap: `sampled`, the linear sampler's filter at
// `uv`, `offset` texels across; or, where `bounded`, the same filter
// through bounded_filter (shading/scene_color_filter.wgsl).
float3 bloom_tap(Texture2D<float4> input_texture,float4 sampled,float2 uv,int2 offset,bool bounded) {
 if (bounded) {
  return bounded_filter(input_texture,uv,offset).rgb;
 }
 return sampled.rgb;
}
// [COD] slide 153, each tap bounded where `bounded`; where
// `first_downsample`, with the Karis average (slide 168) at the exposure
// `exposed`, which no other downsample reads.
float3 sample_input_13_tap(Texture2D<float4> input_texture,float2 uv,bool first_downsample,float exposed,bool bounded) {
 let a=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(-2,2)),uv,int2(-2,2),bounded);
 let b=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(0,2)),uv,int2(0,2),bounded);
 let c=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(2,2)),uv,int2(2,2),bounded);
 let d=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(-2,0)),uv,int2(-2,0),bounded);
 let e=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0.),uv,int2(0),bounded);
 let f=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(2,0)),uv,int2(2,0),bounded);
 let g=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(-2,-2)),uv,int2(-2,-2),bounded);
 let h=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(0,-2)),uv,int2(0,-2),bounded);
 let i=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(2,-2)),uv,int2(2,-2),bounded);
 let j=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(-1,1)),uv,int2(-1,1),bounded);
 let k=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(1,1)),uv,int2(1,1),bounded);
 let l=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(-1,-1)),uv,int2(-1,-1),bounded);
 let m=bloom_tap(input_texture,input_texture.SampleLevel(linear_sampler, uv, 0., int2(1,-1)),uv,int2(1,-1),bounded);
 if (first_downsample) {
  // A weighted average of the groups against fireflies.
  let group0=karis_block(a+b+d+e,exposed);
  let group1=karis_block(b+c+e+f,exposed);
  let group2=karis_block(d+e+g+h,exposed);
  let group3=karis_block(e+f+h+i,exposed);
  let group4=karis_block(j+k+l+m,exposed);
  let average=(group0+group1+group2+group3)*.125+group4*.5;
  return average.rgb/average.w;
 }
 var sampleValue=(a+c+g+i)*.03125;
 sampleValue+=(b+d+f+h)*.0625;
 sampleValue+=(e+j+k+l+m)*.125;
 return sampleValue;
}
// The completed scene into mip 0.
[shader("fragment")]
float4 downsample_first(Output i) : SV_Target0 {
 let exposed=clamp(exposure[int2(0)].r,BLOOM_EXPOSURE_MIN,BLOOM_EXPOSURE_MAX);
 var sampleValue=sample_input_13_tap(scene,i.uv,true,exposed,false);
 // Only an infinite or NaN texel under a tap makes it non-finite (the Karis
 // average of infinity is NaN); then every tap is taken again bounded, so a
 // finite scene costs one test a pixel. A NaN texel, outside the scene
 // colour contract (shading/scene_color.wgsl), may stay NaN.
 if (!all_finite(float4(sampleValue,1.))) {
  sampleValue=sample_input_13_tap(scene,i.uv,true,exposed,true);
 }
 // The floor, in exposed light, keeps zeros from spreading black boxes
 // through the chain, and the most its formats hold keeps it finite.
 sampleValue=min(max(sampleValue,float3(BLOOM_FLOOR/exposed)),float3(BLOOM_MAX));
 return float4(sampleValue,1.);
}
// Mip n - 1 into mip n.
[shader("fragment")]
float4 downsample(Output i) : SV_Target0 {
 return float4(sample_input_13_tap(scene,i.uv,false,0.,false),1.);
}
// Mip n into mip n - 1, blended by the pass's constant.
[shader("fragment")]
float4 upsample(Output i) : SV_Target0 {
 return float4(sample_input_3x3_tent(scene,linear_sampler,i.uv),1.);
}
