// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Luminance.slang"
#include "LocalExposure.slang"
#include "SceneColor.slang"
#include "BloomTent.slang"
#include "Dimensions.slang"
// Local exposure's passes (stages/post/local_exposure.rs), one compute pass
// of dispatches: the bilateral grid and cell means built from the image the
// tone map is about to read, the grid blurred along x, y and slice, the
// means blurred by a wide Gaussian along x and y, and the blurred means
// upsampled four times each way by a cubic B-spline. Patry (SIGGRAPH 2021
// Advances, slides 130-146) and Chen, Paris and Durand (SIGGRAPH 2007,
// sections 2.3 and 3); see local_exposure.wgsl.

// The build reads the image and the frame's 1x1 exposure multiplier and
// writes the grid's sums and the cells' mean V. The image is the completed
// scene with the frame's bloom, as the tone map reads it (tone_map.wgsl
// hdr_scene): mip 0 of bloom's chain through its tent, by the blend
// `bloom::BloomSettings` holds, 0 in a frame without bloom.
[[vk::binding(0, 0)]] Texture2D<float4> local_exposure_scene;
[[vk::binding(1, 0)]] Texture2D<float4> local_exposure_exposure;
[[vk::binding(2, 0)]] [format("rgba16f")] WTexture3D<float4> local_exposure_grid_out;
[[vk::binding(3, 0)]] [format("rgba16f")] WTexture2D<float4> local_exposure_mean_out;
[[vk::binding(9, 0)]] Texture2D<float4> local_exposure_bloom;
struct LocalExposureBloom {
 float composite_blend;
};
[[vk::binding(10, 0)]] ConstantBuffer<LocalExposureBloom> local_exposure_bloom_settings;
// The grid blur reads one grid and writes the other.
[[vk::binding(4, 0)]] Texture3D<float4> local_exposure_grid_in;
[[vk::binding(5, 0)]] [format("rgba16f")] WTexture3D<float4> local_exposure_grid_blurred;
// The Gaussian and the upsample read one 2D image and write another; the
// upsample filters it through an edge-clamping linear sampler, which the
// build filters the bloom through.
[[vk::binding(6, 0)]] Texture2D<float4> local_exposure_image_in;
[[vk::binding(7, 0)]] [format("rgba16f")] WTexture2D<float4> local_exposure_image_out;
[[vk::binding(8, 0)]] SamplerState local_exposure_linear;

// The axis a blur pipeline runs along: 0 x, 1 y, 2 slice.
[[vk::constant_id(0)]] const uint LOCAL_EXPOSURE_AXIS = 0u;

// The build walks at most TILE_SIDE x TILE_SIDE texels of a cell, one
// budget for both axes: a cell of a scene 8192 texels on its longer side
// is 128 across, beyond any size WebGPU's default limits allow. A larger
// cell is walked at a uniform stride, so the walk never grows. It also
// keeps every per-slice sum within binary16 (at most 16384) and a lone
// texel's weight far above binary16's smallest normal after the blur.
static const uint LOCAL_EXPOSURE_TILE_SIDE=128u;
// Chen's five-tap kernel an axis: the binomial 1 4 6 4 1 / 16, a variance
// of one cell (one slice).
static const int LOCAL_EXPOSURE_GRID_TAPS=5;
// The Gaussian of the cells' mean: Patry's radius of 13 cells, sigma a
// third of it, 27 taps.
static const int LOCAL_EXPOSURE_GAUSSIAN_RADIUS=13;
static const float LOCAL_EXPOSURE_GAUSSIAN_SIGMA=13./3.;
// Its weight at each distance from the centre, 0 to the radius:
// exp(-d² / (2 sigma²)), evaluated when the shader is compiled.
static const float LOCAL_EXPOSURE_GAUSSIAN_FALLOFF=-1./(2.*LOCAL_EXPOSURE_GAUSSIAN_SIGMA*LOCAL_EXPOSURE_GAUSSIAN_SIGMA);
static const float LOCAL_EXPOSURE_GAUSSIAN_WEIGHTS[LOCAL_EXPOSURE_GAUSSIAN_RADIUS+1] = {
 exp(0.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),exp(1.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),
 exp(4.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),exp(9.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),
 exp(16.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),exp(25.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),
 exp(36.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),exp(49.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),
 exp(64.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),exp(81.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),
 exp(100.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),exp(121.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),
 exp(144.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF),exp(169.*LOCAL_EXPOSURE_GAUSSIAN_FALLOFF)};
// The upsample's factor each way.
static const uint LOCAL_EXPOSURE_UPSAMPLE=4u;

// The build's workgroup: BUILD_THREADS invocations share a cell, each
// walking every BUILD_THREADS-th of its texels; their sums are added in a
// tree of BUILD_STEPS halvings (local_exposure.rs gives the measurements).
static const uint LOCAL_EXPOSURE_BUILD_THREADS=32u;
static const uint LOCAL_EXPOSURE_BUILD_STEPS=5u;
groupshared float2 local_exposure_partial_sums[LOCAL_EXPOSURE_BUILD_THREADS*LOCAL_EXPOSURE_SLICES];
groupshared float local_exposure_partial_totals[LOCAL_EXPOSURE_BUILD_THREADS];

// One workgroup a cell: the cell's texels (every one, or a uniform stride
// of them past TILE_SIDE) each add V / RANGE and 1, weighted linearly
// between the two nearest slices and not at all in x or y (Patry, slide
// 136), to the cell's slice sums, which are stored undivided as (sum of
// w V / RANGE, sum of w). The cell's mean V is stored beside them. A cell
// is the texels from floor(i size / cells) to floor((i + 1) size / cells),
// at least one each way. The dispatch is one workgroup a cell exactly.
[shader("compute")]
[numthreads(LOCAL_EXPOSURE_BUILD_THREADS,1,1)]
void local_exposure_build(
 uint3 cell : SV_GroupID,
 uint thread : SV_GroupIndex) {
 let cells=textureDimensions(local_exposure_mean_out);
 let size=textureDimensions(local_exposure_scene);
 let start=cell.xy*size/cells;
 let extent=max((cell.xy+1u)*size/cells-start,uint2(1u));
 let stride=(extent+LOCAL_EXPOSURE_TILE_SIDE-1u)/LOCAL_EXPOSURE_TILE_SIDE;
 let steps=(extent+stride-1u)/stride;
 let count=steps.x*steps.y;
 let exposure=local_exposure_exposure[int2(0)].r;
 let blend=local_exposure_bloom_settings.composite_blend;
 float2 sums[LOCAL_EXPOSURE_SLICES] = {};
 var total=0.;
 // The thread's texels, every BUILD_THREADS-th of the cell's in row
 // order: texel k is step (k % steps.x, k / steps.x), walked by adding
 // the stride's own remainder and quotient, one division a thread
 // instead of one a texel.
 var step=uint2(thread%steps.x,thread/steps.x);
 let advance=uint2(LOCAL_EXPOSURE_BUILD_THREADS%steps.x,LOCAL_EXPOSURE_BUILD_THREADS/steps.x);
 // At most TILE_SIDE x TILE_SIDE texels a cell, shared by the threads.
 for (var i=0u;i<LOCAL_EXPOSURE_TILE_SIDE*LOCAL_EXPOSURE_TILE_SIDE/LOCAL_EXPOSURE_BUILD_THREADS;i++) {
  if (step.y>=steps.y) {
   break;
  }
  let p=start+step*stride;
  step+=advance;
  if (step.x>=steps.x) {
   step-=uint2(steps.x,0u);
   step.y+=1u;
  }
  var color=finite_scene_color(local_exposure_scene[p]).rgb;
  if (blend>0.) {
   let uv=(float2(p)+.5)/float2(size);
   color=lerp(color,sample_input_3x3_tent(local_exposure_bloom,local_exposure_linear,uv),blend);
  }
  let v=local_exposure_v(max(color,float3(0.))*exposure);
  let z=local_exposure_slice(v);
  let lower=min(uint(z),LOCAL_EXPOSURE_SLICES-2u);
  let upper_weight=z-float(lower);
  sums[lower]+=(1.-upper_weight)*float2(v/LOCAL_EXPOSURE_RANGE,1.);
  sums[lower+1u]+=upper_weight*float2(v/LOCAL_EXPOSURE_RANGE,1.);
  total+=v;
 }
 for (var s=0u;s<LOCAL_EXPOSURE_SLICES;s++) {
  local_exposure_partial_sums[thread*LOCAL_EXPOSURE_SLICES+s]=sums[s];
 }
 local_exposure_partial_totals[thread]=total;
 GroupMemoryBarrierWithGroupSync();
 for (var level=0u;level<LOCAL_EXPOSURE_BUILD_STEPS;level++) {
  let partner=LOCAL_EXPOSURE_BUILD_THREADS>>(level+1u);
  if (thread<partner) {
   for (var s=0u;s<LOCAL_EXPOSURE_SLICES;s++) {
    local_exposure_partial_sums[thread*LOCAL_EXPOSURE_SLICES+s]+=
     local_exposure_partial_sums[(thread+partner)*LOCAL_EXPOSURE_SLICES+s];
   }
   local_exposure_partial_totals[thread]+=local_exposure_partial_totals[thread+partner];
  }
  GroupMemoryBarrierWithGroupSync();
 }
 if (thread==0u) {
  for (var s=0u;s<LOCAL_EXPOSURE_SLICES;s++) {
   local_exposure_grid_out.Store(uint3(cell.xy,s), float4(local_exposure_partial_sums[s],0.,0.));
  }
  local_exposure_mean_out.Store(cell.xy, float4(local_exposure_partial_totals[0]/float(count),0.,0.,0.));
 }
}

// The unit step along LOCAL_EXPOSURE_AXIS.
int3 local_exposure_axis() {
 return int3(
  int(LOCAL_EXPOSURE_AXIS==0u),
  int(LOCAL_EXPOSURE_AXIS==1u),
  int(LOCAL_EXPOSURE_AXIS==2u));
}

// One axis of the grid's blur: the binomial kernel, the frame's edges
// clamped in x and y. Past the end slices the grid holds nothing, since V
// is clamped within the range, so the slice blur takes no tap there
// (Chen's grid is zero where no texel lies) rather than repeating an end
// slice, which would weigh its texels 11/16 at their own slice where the
// kernel gives 6/16.
[shader("compute")]
[numthreads(8,8,1)]
void local_exposure_blur_grid(uint3 id : SV_DispatchThreadID) {
 let size=int3(textureDimensions(local_exposure_grid_in));
 let p=int3(id);
 if (any(p>=size)) {
  return;
 }
 float weights[LOCAL_EXPOSURE_GRID_TAPS] = {1.,4.,6.,4.,1.};
 var sum=float4(0.);
 for (var t=0;t<LOCAL_EXPOSURE_GRID_TAPS;t++) {
  let q=p+(t-LOCAL_EXPOSURE_GRID_TAPS/2)*local_exposure_axis();
  if (q.z<0||q.z>=size.z) {
   continue;
  }
  sum+=weights[t]*local_exposure_grid_in[clamp(q,int3(0),size-1)];
 }
 local_exposure_grid_blurred.Store(id, sum/16.);
}

// One axis of the cells' mean's Gaussian, normalised, edges clamped.
[shader("compute")]
[numthreads(8,8,1)]
void local_exposure_gaussian(uint3 id : SV_DispatchThreadID) {
 let size=int2(textureDimensions(local_exposure_image_in));
 let p=int2(id.xy);
 if (any(p>=size)) {
  return;
 }
 let axis=local_exposure_axis().xy;
 var sum=0.;
 var weights=0.;
 for (var t=-LOCAL_EXPOSURE_GAUSSIAN_RADIUS;t<=LOCAL_EXPOSURE_GAUSSIAN_RADIUS;t++) {
  let w=LOCAL_EXPOSURE_GAUSSIAN_WEIGHTS[abs(t)];
  let q=clamp(p+t*axis,int2(0),size-1);
  sum+=w*local_exposure_image_in[q].r;
  weights+=w;
 }
 local_exposure_image_out.Store(p, float4(sum/weights,0.,0.,0.));
}

// The uniform cubic B-spline's weights at fraction f for the taps at
// -1, 0, 1 and 2.
float4 local_exposure_spline(float f) {
 let g=1.-f;
 return float4(
  g*g*g,
  3.*f*f*f-6.*f*f+4.,
  -3.*f*f*f+3.*f*f+3.*f+1.,
  f*f*f)/6.;
}

// The blurred means upsampled UPSAMPLE times each way by the cubic
// B-spline (Patry, slide 140) in four linear samples, as Godot b130438's
// texture2D_bicubic (servers/rendering/renderer_rd/shaders/effects/
// tonemap.glsl, MIT, ../../LICENSE-godot.txt) upsamples its glow, after Sigg
// and Hadwiger (GPU Gems 2, chapter 20): along each axis, each pair of the
// spline's four taps is one linear sample between them at the offset that
// weighs them as the spline does (Godot's h0 and h1), scaled by their
// summed weight (g0 and g1). The sampler clamps to the edge, as the taps
// are clamped. Modified: translated to WGSL, the spline's weights taken
// once a pixel, and positions in texels of the means.
[shader("compute")]
[numthreads(8,8,1)]
void local_exposure_upsample(uint3 id : SV_DispatchThreadID) {
 let out_size=textureDimensions(local_exposure_image_out);
 if (any(id.xy>=out_size)) {
  return;
 }
 let size=float2(textureDimensions(local_exposure_image_in));
 let position=(float2(id.xy)+.5)/float(LOCAL_EXPOSURE_UPSAMPLE)-.5;
 let corner=floor(position);
 let wx=local_exposure_spline(position.x-corner.x);
 let wy=local_exposure_spline(position.y-corner.y);
 // Each over 1/6 at any fraction, so the offsets are finite.
 let g0=float2(wx.x+wx.y,wy.x+wy.y);
 let g1=float2(wx.z+wx.w,wy.z+wy.w);
 // The samples' positions as UV: texel centres lie at whole positions.
 let p0=(corner-.5+float2(wx.y,wy.y)/g0)/size;
 let p1=(corner+1.5+float2(wx.w,wy.w)/g1)/size;
 let s00=local_exposure_image_in.SampleLevel(local_exposure_linear, p0, 0.).r;
 let s10=local_exposure_image_in.SampleLevel(local_exposure_linear, float2(p1.x,p0.y), 0.).r;
 let s01=local_exposure_image_in.SampleLevel(local_exposure_linear, float2(p0.x,p1.y), 0.).r;
 let s11=local_exposure_image_in.SampleLevel(local_exposure_linear, p1, 0.).r;
 let sum=g0.y*(g0.x*s00+g1.x*s10)+g1.y*(g0.x*s01+g1.x*s11);
 local_exposure_image_out.Store(id.xy, float4(sum,0.,0.,0.));
}
