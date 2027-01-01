// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "BloomTent.slang"
#include <sgl/color_space.slang>
#include "PostDither.slang"
#include "Fsr1.slang"
#include "LocalExposure.slang"

// Tone mapping: the frame's exposure, Bevy's colour grading and the selected
// display transform, from the HDR scene to display-referred linear colour, dithered as it
// is written to the output. Where SMAA runs, the scene is tone mapped at the
// scene size first, SMAA antialiases that, and the result is resampled to
// the output and dithered, as Godot and Bevy run SMAA after tone mapping
// and before upscaling. Where sharpening is in effect, the final pass, which
// writes the output transfer and dither, runs AMD's RCAS (fsr1.wgsl) over
// the display-referred image at the output size first; where spatial
// upscaling runs unsharpened, it runs EASU (fsr1.wgsl) itself.
//
// Colour grading ports Bevy 9d12036
// crates/bevy_core_pipeline/src/tonemapping.wesl (LEVEL_MARGIN,
// saturation, sectional_color_grading and tone_mapping's
// grading), crates/bevy_render/src/color_operations.wesl (rgb_to_hsv,
// hsv_to_rgb) and crates/bevy_render/src/maths.wesl (powsafe), MIT OR
// Apache-2.0 (../../LICENSE-bevy.txt). Changes: the frame's one exposure
// multiplies the scene first and grading has none of its own; the white
// balance always runs; rgb_to_hsv gives grey a hue of 0 instead of dividing
// by its zero chroma; a negative hue remainder is shifted into [0, 2π),
// hsv_to_rgb's input range, instead of retaining Bevy's signed remainder;
// the dark crossfade's residual weights shadows, fixing Bevy 9d12036's
// highlights residual (sectional_color_grading, line 306); the crossfades
// narrow to meet where the midtone range is narrower than both, where
// Bevy's overlap and jump; and the graded colour is held within the
// scene's bound, as a section's ASC CDL can overflow it.
//
// AgX ports Filament ef1a133 filament/src/ToneMapper.cpp (AgxToneMapper with
// its looks, agxLook) as filament/src/details/ColorGrading.cpp applies a
// custom ToneMapper on its non-FILMIC path: from sRGB to Rec. 2020 primaries
// (selectColorGradingTransformIn, 743-755, with filament/src/ColorSpaceUtils.h),
// the tone mapper, back to sRGB and saturated (hdrColorAt, 1068-1088);
// Apache-2.0, see ../../LICENSE-filament.txt. Modified: translated to WGSL; the colour space
// matrices and AgXOutsetMatrix (the inverse of AgXOutsetMatrixInv) are
// evaluated; the looks' zero CDL offset is left out; a look saturates about
// the luminance after its slope and power (agx_look, D-117).
//
// The output's deband dither and transfer are dither.wgsl's.
struct ColorGrading {
 float3x3 balance;
 float3 saturation;
 float3 contrast;
 float3 gamma;
 float3 gain;
 float3 lift;
 float2 midtone_range;
 float hue;
 float post_saturation;
 // TONE_KHRONOS_NEUTRAL, TONE_ACES_FILMIC or an AGX_LOOK value.
 uint tone_mapping;
 // Nonzero where the three sections grade nothing
 // (ColorGradingUniform::new): sectional_color_grading is then the
 // identity and runs none of its arithmetic.
 uint neutral;
};
// The frame's exposure multiplier (`stages::exposure`).
[[vk::binding(0, 1)]] Texture2D<float4> exposure;
[[vk::binding(1, 1)]] ConstantBuffer<ColorGrading> grading;
// Local exposure's blurred grid and upsampled base (`local_exposure.wgsl`),
// 1-texel placeholders while it is off, and whether it is on.
[[vk::binding(3, 1)]] Texture3D<float4> local_exposure_grid;
[[vk::binding(4, 1)]] Texture2D<float4> local_exposure_base;
[[vk::binding(5, 1)]] ConstantBuffer<LocalExposure> local_exposure;
static const float FRAC_PI_3=1.0471975512;
static const float PI_2=6.283185307179586;
// Half the crossfade between shadows and midtones and between midtones and
// highlights, where the midtone range spans both.
static const float LEVEL_MARGIN=.1;
float3 powsafe(float3 color,float power) {
 return pow(abs(color),float3(power))*sign(color);
}
float3 hsv_to_rgb(float3 hsv) {
 let n=float3(5.,3.,1.);
 let k=(n+hsv.x/FRAC_PI_3)%6.;
 return hsv.z-hsv.z*hsv.y*max(float3(0.),min(k,min(4.-k,float3(1.))));
}
float3 rgb_to_hsv(float3 rgb) {
 let x_max=max(rgb.r,max(rgb.g,rgb.b));
 let x_min=min(rgb.r,min(rgb.g,rgb.b));
 let c=x_max-x_min;
 var swizzle=float3(0.);
 if (x_max==rgb.r) {
  swizzle=float3(rgb.gb,0.);
 } else if (x_max==rgb.g) {
  swizzle=float3(rgb.br,2.);
 } else {
  swizzle=float3(rgb.rg,4.);
 }
 var h=0.;
 if (c>0.) {
  h=FRAC_PI_3*frac(((swizzle.x-swizzle.y)/c+swizzle.z)/6.)*6.;
 }
 var s=0.;
 if (x_max>0.) {
  s=c/x_max;
 }
 return float3(h,s,x_max);
}
// Rec. 709 luminance mixed with the colour: 0 is grey, 1 unchanged.
float3 saturation(float3 color,float saturation_amount) {
 let luma=luminance(color);
 return lerp(float3(luma),color,float3(saturation_amount));
}
// Bevy's grading of shadows, midtones and highlights, blended near the
// midtone range's ends. Bevy 9d12036 assigns the dark crossfade's residual
// to highlights; corrected here to blend the adjacent shadows and midtones.
// Reference consulted (no code copied): Blender c31386f6's
// source/blender/compositor/shaders/library/gpu_shader_compositor_color_correction.glsl,
// node_composite_color_correction, whose dark crossfade weights shadows.
// Each crossfade is half the midtone range wide either side where that is
// under LEVEL_MARGIN, so the two meet at its middle and never overlap,
// where Bevy's fixed margins overlap and highlights jump from none to half
// at its end; a range that is empty or reversed has no crossfades.
// Each section's gamma is at least 1e-4 (ColorGradingUniform::new).
// Sections that are all neutral (saturation, contrast, gamma and gain 1,
// lift 0: `grading.neutral`) leave the colour as it is, which the
// arithmetic below would only round: none of it runs then, its power
// included, and the colour takes the scene's bound alone (D-175).
float3 sectional_color_grading(float3 inValue) {
 if (grading.neutral!=0u) {
  return clamp(inValue,float3(0.),float3(SCENE_COLOR_MAX));
 }
 var color=inValue;
 let level=(color.r+color.g+color.b)/3.;
 var levels=float3(0.);
 let midtone_range=grading.midtone_range;
 let margin=min(LEVEL_MARGIN,.5*max(midtone_range.y-midtone_range.x,0.));
 // Each crossfade's branch runs only where its margin is above 0.
 if (level<midtone_range.x-margin) {
  levels.x=1.;
 } else if (level<midtone_range.x+margin) {
  levels.y=(level-midtone_range.x)*.5/margin+.5;
  levels.x=1.-levels.y;
 } else if (level<midtone_range.y-margin) {
  levels.y=1.;
 } else if (level<midtone_range.y+margin) {
  levels.z=(level-midtone_range.y)*.5/margin+.5;
  levels.y=1.-levels.z;
 } else {
  levels.z=1.;
 }
 let contrast=dot(levels,grading.contrast);
 let saturation=dot(levels,grading.saturation);
 let gamma=dot(levels,grading.gamma);
 let gain=dot(levels,grading.gain);
 let lift=dot(levels,grading.lift);
 let luma=luminance(color);
 color=luma+saturation*(color-luma);
 color=.5+(color-.5)*contrast;
 // ASC CDL: (i × gain + lift)^(1 / gamma), which can overflow to
 // infinity: held within the scene's bound, which the curves take to
 // their white, as they take an infinite scene texel (finite_filtered).
 color=powsafe(color*gain+lift,1./gamma);
 return clamp(color,float3(0.),float3(SCENE_COLOR_MAX));
}
static const float3x3 SRGB_TO_REC2020 = float3x3(
 float3(.627507389,.069107726,.016396480),
 float3(.329277724,.919504464,.088024333),
 float3(.043303847,.011359092,.895513475));
static const float3x3 REC2020_TO_SRGB = float3x3(
 float3(1.660213470,-.124552041,-.018155023),
 float3(-.587564290,1.132946134,-.100604795),
 float3(-.072827578,-.008348331,1.118831873));
// Blender's AgX matrices for Rec. 2020 primaries
// (EaryChow/AgX_LUT_Gen AgXBaseRec2020.py), column by column.
static const float3x3 AGX_INSET_MATRIX = float3x3(
 float3(.856627153315983,.137318972929847,.11189821299995),
 float3(.0951212405381588,.761241990602591,.0767994186031903),
 float3(.0482516061458583,.101439036467562,.811302368396859));
static const float3x3 AGX_OUTSET_MATRIX = float3x3(
 float3(1.127100587,-.141329765,-.141329765),
 float3(-.110606641,1.157823682,-.110606641),
 float3(-.016493939,-.016493937,1.251936436));
// log2(2^-10 × 0.18) and log2(2^6.5 × 0.18).
static const float AGX_MIN_EV=-12.47393;
static const float AGX_MAX_EV=4.026069;
// The iolite engine's polynomial fit of AgX's sigmoid.
float3 agx_default_contrast_approx(float3 x) {
 let x2=x*x;
 let x4=x2*x2;
 let x6=x4*x2;
 return -17.86*x6*x+78.01*x6-126.7*x4*x+92.06*x4-28.72*x2*x+4.361*x2-.1718*x+.002857;
}
// Filament's AgxLook values.
static const uint TONE_KHRONOS_NEUTRAL=0u;
static const uint TONE_ACES_FILMIC=1u;
static const uint AGX_LOOK_NONE=2u;
static const uint AGX_LOOK_PUNCHY=3u;
static const uint AGX_LOOK_GOLDEN=4u;
// Filament's agxLook of the sigmoid's output: an ASC CDL slope and power,
// then saturation about the Rec. 709 luminance of their result, as ASC CDL
// 1.2 saturates; Filament takes the luminance before the slope and power
// (D-117).
float3 agx_look(float3 inValue) {
 let look=grading.tone_mapping;
 if (look==AGX_LOOK_NONE) {
  return inValue;
 }
 var slope=float3(1.);
 var power=float3(1.);
 var sat=1.;
 if (look==AGX_LOOK_GOLDEN) {
  slope=float3(1.,.9,.5);
  power=float3(.8);
  sat=1.3;
 }
 if (look==AGX_LOOK_PUNCHY) {
  power=float3(1.35);
  sat=1.4;
 }
 let v=pow(inValue*slope,power);
 let luma=luminance(v);
 return luma+sat*(v-luma);
}
// Filament's AgX of linear Rec. 2020 colour.
float3 agx(float3 color) {
 var v=max(float3(0.),color);
 v=mul(v, AGX_INSET_MATRIX);
 // Log2 encoding.
 v=max(v,float3(1e-10));
 v=log2(v);
 v=(v-AGX_MIN_EV)/(AGX_MAX_EV-AGX_MIN_EV);
 v=clamp(v,float3(0.),float3(1.));
 v=agx_default_contrast_approx(v);
 v=agx_look(v);
 v=mul(v, AGX_OUTSET_MATRIX);
 // Linearize.
 return pow(max(float3(0.),v),float3(2.2));
}
// KhronosGroup/ToneMapping 180b1a7, PBR_Neutral/pbrNeutral.glsl,
// PBRNeutralToneMapping; Apache-2.0, ../../LICENSE-khronos-tone-mapping.txt.
// Translated to WGSL; exposure is applied once by tone_map before grading.
float3 khronos_pbr_neutral(float3 input) {
 static const float START_COMPRESSION=.8-.04;
 static const float DESATURATION=.15;
 let x=min(input.r,min(input.g,input.b));
 var offset=.04;
 if (x<.08) { offset=x-6.25*x*x; }
 var color=input-float3(offset);
 let peak=max(color.r,max(color.g,color.b));
 if (peak<START_COMPRESSION) { return color; }
 let d=1.-START_COMPRESSION;
 let new_peak=1.-d*d/(peak+d-START_COMPRESSION);
 color*=new_peak/peak;
 let g=1.-1./(DESATURATION*(peak-new_peak)+1.);
 return lerp(color,float3(new_peak),g);
}
// Three.js r185 (2431a09), ACESFilmicToneMapping / RRTAndODTFit,
// src/renderers/shaders/ShaderChunk/tonemapping_pars_fragment.glsl.js;
// MIT, ../../LICENSE-three.txt. Stephen Hill's ACES fit follows
// selfshadow/ltc_code (../../LICENSE-ltc-code.txt). Translated to Slang, exposure remains
// the frame's one multiplier. The intrinsic Three.js 1/0.6 scale is retained.
float3 aces_filmic(float3 color) {
 let input_matrix=float3x3(
  float3(.59719,.07600,.02840),
  float3(.35458,.90834,.13383),
  float3(.04823,.01566,.83777));
 let output_matrix=float3x3(
  float3(1.60475,-.10208,-.00327),
  float3(-.53108,1.10813,-.07276),
  float3(-.07367,-.00605,1.07602));
 let v=mul((color/.6), input_matrix);
 let a=v*(v+.0245786)-.000090537;
 let b=v*(.983729*v+.4329510)+.238081;
 return clamp(mul((a/b), output_matrix),float3(0.),float3(1.));
}
// The exposed, locally exposed, graded and tone-mapped colour of linear
// HDR `hdr` at `uv`.
float3 tone_map(float3 hdr,float2 uv) {
 var color=max(hdr,float3(0.))*exposure[int2(0)].r;
 if (local_exposure.enabled!=0u) {
  color*=local_exposure_multiplier(
   local_exposure_grid,local_exposure_base,linear_sampler,uv,color,
   float2(local_exposure.highlight_contrast,local_exposure.shadow_contrast));
 }
 return grade_exposed(color);
}
float3 grade_exposed(in float3 color) {
 if (grading.hue!=0.) {
  var hsv=rgb_to_hsv(color);
  hsv.r=(hsv.r+grading.hue)%PI_2;
  // WGSL's remainder keeps the dividend's sign; HSV needs a positive angle.
  if (hsv.r<0.) {
   hsv.r+=PI_2;
  }
  color=hsv_to_rgb(hsv);
 }
 color=max(mul(color, grading.balance),float3(0.));
 color=sectional_color_grading(color);
 if (grading.tone_mapping==TONE_KHRONOS_NEUTRAL) {
  color=khronos_pbr_neutral(color);
 } else if (grading.tone_mapping==TONE_ACES_FILMIC) {
  color=aces_filmic(color);
 } else {
  color=mul(agx(mul(color, SRGB_TO_REC2020)), REC2020_TO_SRGB);
 }
 color=saturation(color,grading.post_saturation);
 return clamp(color,float3(0.),float3(1.));
}
// The tone-mapped target is already at output resolution: the copy dithers
// each texel as the direct path does, encoded for the output alike.
[shader("fragment")]
float4 copy_pixel(Output i) : SV_Target0 {
 let color=scene[int2(i.position.xy)];
 return float4(dither(color.rgb,i.position.xy),color.a);
}
// The completed scene at `uv`, within the bound the passes after
// composition read it within (finite_filtered,
// shading/scene_color_filter.wgsl), with the frame's bloom: Bevy's last
// upsample (bloom.wesl upsample, its blend constant
// `bloom_settings.composite_blend`), mip 0 of the chain through the tent
// mixed into the scene, taken here as the scene is read where Bevy blends
// it into the scene's own target in a pass (D-175). A frame without bloom
// has a blend of 0 and reads no bloom. Both are bounded (the scene by
// finite_filtered, the chain by BLOOM_MAX), so their mix is.
float3 hdr_scene(float2 uv) {
 let completed=finite_filtered(scene,scene.SampleLevel(linear_sampler, uv, 0.),uv,int2(0)).rgb;
 let blend=bloom_settings.composite_blend;
 if (blend>0.) {
  return lerp(completed,sample_input_3x3_tent(bloom,linear_sampler,uv),blend);
 }
 return completed;
}
// A standalone pass without a local exposure grid needs no 3D binding.
float3 tone_global(float2 uv) {
 return grade_exposed(max(hdr_scene(uv),float3(0.))*exposure[int2(0)].r);
}
[shader("fragment")]
float4 present_global(Output i) : SV_Target0 { return float4(tone_global(i.uv),1.); }
[shader("fragment")]
float4 present_global_direct(Output i) : SV_Target0 { return present_rounded(tone_global(i.uv),i.position.xy); }
[shader("fragment")]
float4 present_global_encoded(Output i) : SV_Target0 { return float4(fsr1_encode(tone_global(i.uv)),1.); }
[shader("fragment")]
float4 present(Output i) : SV_Target0 {
 return float4(tone_map(hdr_scene(i.uv),i.uv),1.);
}
[shader("fragment")]
float4 present_direct(Output i) : SV_Target0 {
 return present_rounded(tone_map(hdr_scene(i.uv),i.uv),i.position.xy);
}
// Into the output-size gamma-2 target RCAS sharpens (fsr1::ENCODED).
[shader("fragment")]
float4 present_encoded(Output i) : SV_Target0 {
 return float4(fsr1_encode(tone_map(hdr_scene(i.uv),i.uv)),1.);
}
// The antialiased tone-mapped scene, at the scene size, resampled to the
// tone-mapped target.
[shader("fragment")]
float4 resample(Output i) : SV_Target0 {
 return float4(scene.Sample(linear_sampler, i.uv).rgb,1.);
}
// The antialiased tone-mapped scene resampled to the output, as `resample`
// and the copy write it.
[shader("fragment")]
float4 resample_direct(Output i) : SV_Target0 {
 return present_rounded(scene.Sample(linear_sampler, i.uv).rgb,i.position.xy);
}
// Sharpening (`tone_map::SharpeningUniform`): RCAS's strength, FsrRcasCon's
// exp2(-stops) of AMD's sharpness s, 2 - 2s stops, and the output size.
// Bindings 0 and 1 of group 1 are tone mapping's look, which the final pass
// does not bind.
struct Sharpening {
 float strength;
 uint2 output_size;
};
[[vk::binding(2, 1)]] ConstantBuffer<Sharpening> sharpening;
// The final pass's RCAS at the output pixel `p`, decoded to linear colour,
// over the display-referred image at the output size: linear display colour
// loaded, whose taps take FSR1's gamma-2 form first (`sharpen_display`);
// the same, linearly sampled from a smaller scene at the output pixels'
// centres, which is RCAS over the scene resampled to the output without
// that image (`sharpen_resampled`); or gamma 2 already, from EASU or
// tone mapping (`sharpen_encoded_at`).
float3 sharpen_display(int2 p) {
 let last=fsr1_last();
 let color=fsr1_rcas(
  fsr1_load(p+int2(0,-1),last),fsr1_load(p+int2(-1,0),last),fsr1_load(p,last),
  fsr1_load(p+int2(1,0),last),fsr1_load(p+int2(0,1),last),sharpening.strength);
 return color*color;
}
// The scene linearly sampled at the output pixel `p`, clamped to the
// output's edge as RCAS's loads clamp, in gamma 2.
float3 resampled_tap(int2 p) {
 let size=int2(sharpening.output_size);
 let uv=(float2(clamp(p,int2(0),size-int2(1)))+.5)/float2(size);
 return fsr1_encode(scene.SampleLevel(linear_sampler, uv, 0.).rgb);
}
float3 sharpen_resampled(int2 p) {
 let color=fsr1_rcas(
  resampled_tap(p+int2(0,-1)),resampled_tap(p+int2(-1,0)),resampled_tap(p),
  resampled_tap(p+int2(1,0)),resampled_tap(p+int2(0,1)),sharpening.strength);
 return color*color;
}
float3 sharpen_encoded_at(int2 p) {
 let last=fsr1_last();
 let color=fsr1_rcas(
  fsr1_load_linear(p+int2(0,-1),last),fsr1_load_linear(p+int2(-1,0),last),fsr1_load_linear(p,last),
  fsr1_load_linear(p+int2(1,0),last),fsr1_load_linear(p+int2(0,1),last),sharpening.strength);
 return color*color;
}
// EASU from the scene to the output, unsharpened, decoded.
float3 upscale_at(float2 uv) {
 let color=fsr1_easu_at(uv);
 return color*color;
}
// Each final pass into the tone-mapped target, then the same written to the
// output as the copy writes it.
[shader("fragment")]
float4 sharpen(Output i) : SV_Target0 {
 return float4(sharpen_display(int2(i.position.xy)),1.);
}
[shader("fragment")]
float4 sharpen_direct(Output i) : SV_Target0 {
 return present_rounded(sharpen_display(int2(i.position.xy)),i.position.xy);
}
[shader("fragment")]
float4 sharpen_resampled_linear(Output i) : SV_Target0 {
 return float4(sharpen_resampled(int2(i.position.xy)),1.);
}
[shader("fragment")]
float4 sharpen_resampled_direct(Output i) : SV_Target0 {
 return present_rounded(sharpen_resampled(int2(i.position.xy)),i.position.xy);
}
[shader("fragment")]
float4 sharpen_encoded(Output i) : SV_Target0 {
 return float4(sharpen_encoded_at(int2(i.position.xy)),1.);
}
[shader("fragment")]
float4 sharpen_encoded_direct(Output i) : SV_Target0 {
 return present_rounded(sharpen_encoded_at(int2(i.position.xy)),i.position.xy);
}
[shader("fragment")]
float4 upscale(Output i) : SV_Target0 {
 return float4(upscale_at(i.uv),1.);
}
[shader("fragment")]
float4 upscale_direct(Output i) : SV_Target0 {
 return present_rounded(upscale_at(i.uv),i.position.xy);
}
