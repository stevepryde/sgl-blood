// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
// Depth of field: Wicked Engine's tiled scatter-as-gather, after Jimenez 2014
// ("Next Generation Post Processing in Call of Duty: Advanced Warfare"), over
// the antialiased frame (stages/depth_of_field.rs), with Bevy's thin-lens
// circle of confusion.
//
// Ports Wicked Engine 4323a33 WickedEngine/shaders/depthOfFieldHF.hlsli,
// depthoffield_tileMaxCOC_horizontalCS.hlsl,
// depthoffield_tileMaxCOC_verticalCS.hlsl,
// depthoffield_neighborhoodMaxCOCCS.hlsl, depthoffield_prepassCS.hlsl (and
// its _earlyexit variant), depthoffield_mainCS.hlsl (and its _cheap and
// _earlyexit variants), depthoffield_postfilterCS.hlsl and
// depthoffield_upsampleCS.hlsl, with wiRenderer.cpp's
// Postprocess_DepthOfField, MIT (../../LICENSE-wicked.txt). The circle of
// confusion is Bevy 706fdd9 (v0.17.3) crates/bevy_post_process/src/dof/
// dof.wgsl calculate_circle_of_confusion, with mod.rs's focal length,
// MIT OR Apache-2.0 (../../LICENSE-bevy.txt). What counts as in focus is
// Filament ef1a133 filament/src/materials/dof/dofUtils.fs
// (MAX_IN_FOCUS_COC, cocToAlpha and isTrivialTile), as dofCombine.mat and
// dofMedian.mat apply them, Apache-2.0 (../../LICENSE-filament.txt). Changes:
// - The circle of confusion is the thin lens's (Bevy), as a radius in
//   pixels of the half-size gather: coc_scale |z - focus| / z, z the view
//   depth in metres, at most DOF_MAX_COC. Wicked squares |1 - focus / z| and
//   scales it by a strength, capped at 18.
// - DOF_MAX_COC is half a tile (one tile of the scene's pixels), the reach of
//   the 3x3 tile neighbourhood, as McGuire et al. 2012 and the ported motion
//   blur clamp to the tile size.
// - Depth is linear view depth in metres (shading/depth.wgsl), at most
//   DOF_MAX_DEPTH so the sky's stays finite in a half float. Wicked's is
//   linear depth over its far plane: its depth scales (z_far * 1.5 in
//   DepthCmp2, z_far * 2 in the prepass, z_far in the upsample) become 1.5,
//   2 and 1 per metre.
// - The gather's rings: the level's (DepthOfField.rings: 2, 3 or 4 of
//   Wicked's 4-ring disc), fewer in a tile whose largest radius is under
//   that many half-size pixels (floor), so its rings stay at least a pixel
//   apart. Wicked counts ceil(sqrt(maxcoc) * 3) clamped to 3, which is
//   always 3 where the gather runs (maxcoc >= 1), and its kernel places
//   ring k at k/4 of the radius while its spread test takes ring k at k/3:
//   here ring k of n lies at k/n of the tile's largest radius, where
//   SpreadCmp takes it. Measured against Wicked's (three rings at k/4):
//   an edge 18.7 px of thin-lens radius away from focus spreads by 0.88 of
//   that radius with Wicked's and 1.16 with these (a uniform disc's is 1;
//   scenario_depth_of_field), and on the water example's dof-medium run at
//   1920x1080 on an Apple M5 the stage took 0.95 ms with Wicked's and
//   0.91-0.92 ms with these.
// - The prepass's ring taps read depth at the render-size texel under each
//   tap; Wicked reads its linear depth's half-size mip, which SGL3D does
//   not keep.
// - SampleAlpha takes the radius at least DOF_SINGLE_PIXEL_RADIUS before
//   dividing, the same value as Wicked's min of the two reciprocals
//   without dividing by zero at the plane of focus.
// - The frame's colour is read through finite_scene_color
//   (shading/scene_color.wgsl), as motion blur's is: one texel of +infinity
//   would make every gather that reaches it infinite or NaN. The prepass's
//   filtered taps read it through finite_filtered
//   (shading/scene_color_filter.wgsl), as post's do: the hardware filter of
//   such a texel is infinite or NaN before a bound can act.
// - One dispatch runs every tile, and each workgroup (inside one tile) takes
//   its tile's form from the tile neighbourhood: under DOF_IN_FOCUS_COC of
//   blur copies (early exit), circles of confusion within a pixel of each
//   other average (cheap), else the weighted gather. Wicked lists tiles for
//   three indirect dispatches, as the ported motion blur also does not.
// - In focus is under one frame pixel of radius (DOF_IN_FOCUS_COC),
//   Filament's MAX_IN_FOCUS_COC (D-112): a tile whose neighbourhood blurs
//   less exits early, where Wicked's exits under a half-size pixel; its
//   foreground coverage is 0, where Wicked stores 1; the postfilter copies
//   it, as Filament's median skips its trivial tiles; the composite leaves
//   it the frame's, as Filament's does; and elsewhere the composite takes a
//   pixel's own circle of confusion through coc_to_alpha, 0 there and 1
//   from a half-size pixel, where Wicked takes it from 0. So a pixel in
//   focus that no nearer blur covers is the frame's, and the copy of an
//   early-exit tile, which keeps one frame pixel in four, is never shown.
//   Wicked's coverage of 1 took such a pixel, a metre behind its
//   neighbourhood's nearest depth, to the half-size image by the
//   neighbourhood's largest circle of confusion, and reached the border
//   pixels of the gathering tile beside it through the median and the
//   composite's filter.
// - The main pass's alpha rides in its target's alpha, and the postfilter's
//   in its own, in rgba16float storage targets (WebGPU has no storage
//   R11G11B10 or R8); tiles hold (smallest depth, largest and smallest
//   circle of confusion) of their pixels, or neighbourhood, in one target.
// - One tile pass (dof_tiles), a workgroup a tile, reduces the tile's
//   pixels through workgroup memory, where Wicked's horizontal and
//   vertical passes reduce them through a target of the tile columns' rows:
//   the same smallest and largest of the same pixels, without that target
//   or its pass (D-175).
// - The presort is the background weight alone, 8 bits (rgba8unorm: WebGPU
//   has no storage R8), and the circle of confusion rides in the
//   prefilter's alpha: the gather takes a tap's SampleAlpha from that
//   radius and its foreground weight as the rest, where Wicked reads the
//   radius and both products from an R11G11B10 presort. An early-exit
//   pixel's radius is DOF_NO_TAP, which weighs nothing, as Wicked's cleared
//   presort does (D-175).
// - The postfilter's median is of the 3x3 half-size pixels its circle of
//   offsets point-samples, which Smith 1996's network gives in any order.
// - Every loop runs a fixed count (a thread's rows of a tile's
//   DOF_TILESIZE pixels, 3x3 tiles, DOF_PREFILTER_TAPS) or at most
//   DOF_MAX_SAMPLES, the 4-ring disc, whatever the uniform says (AR-12).

struct DepthOfField {
 // The perspective projection's near plane.
 float near;
 // Circle-of-confusion radius, in half-size pixels, per unit of
 // |z - focus| / z.
 float coc_scale;
 // Metres along the view to the plane in focus.
 float focus;
 // The level's rings.
 uint rings;
 // The depth target's size over the frame's: depth texels per frame pixel.
 float2 render_scale;
};
[[vk::binding(0, 0)]] ConstantBuffer<DepthOfField> settings;
// The surface's depth at the render size.
[[vk::binding(1, 0)]] DepthTexture2D texture_depth;
// The antialiased frame, at the scene size.
[[vk::binding(2, 0)]] Texture2D<float4> input;
// The tile pass's tiles, or the tile neighbourhoods: smallest depth,
// largest and smallest circle of confusion.
[[vk::binding(3, 0)]] Texture2D<float4> tiles;
[[vk::binding(4, 0)]] [format("rgba16f")] WTexture2D<float4> output;
[[vk::binding(5, 0)]] [format("rgba8")] WTexture2D<float4> output_presort;
// The prepass's presort: the background's share of the pixel's weight
// (DepthCmp2), the foreground's being the rest.
[[vk::binding(6, 0)]] Texture2D<float4> texture_presort;
// The prepass's prefiltered colour, and in alpha the pixel's circle of
// confusion, or DOF_NO_TAP.
[[vk::binding(7, 0)]] Texture2D<float4> texture_prefilter;
// The main pass's colour and alpha.
[[vk::binding(8, 0)]] Texture2D<float4> texture_main;
// The postfilter's colour and alpha.
[[vk::binding(9, 0)]] Texture2D<float4> texture_postfilter;
[[vk::binding(10, 0)]] SamplerState sampler_linear_clamp;

// Frame pixels per tile side (stages/depth_of_field.rs TILE_SIZE).
[[vk::constant_id(0)]] const uint DOF_TILESIZE = 32u;

// The largest circle of confusion, in half-size pixels: one tile of the
// frame.
float dof_max_coc() {
 return 0.5*float(DOF_TILESIZE);
}
// The farthest depth, in metres, the passes keep.
static const float DOF_MAX_DEPTH=60000.0;
// The circle of confusion, in half-size pixels, under which a pixel is in
// focus: one frame pixel of radius, Filament's MAX_IN_FOCUS_COC.
static const float DOF_IN_FOCUS_COC=0.5;
// The circle of confusion the prepass stores for an early-exit pixel: a
// tap there weighs nothing in the gather.
static const float DOF_NO_TAP=-1.0;
// The prepass's ring: the disc's first.
static const uint DOF_PREFILTER_TAPS=8u;
static const uint DOF_MAX_RINGS=4u;
// The disc's samples, all four rings.
static const uint DOF_MAX_SAMPLES=80u;

// Linear view depth in metres at frame position `position` (frame pixels),
// edge texels beyond it.
float dof_depth(float2 position) {
 let dimensions=textureDimensions(texture_depth);
 let texel=min(uint2(max(position*settings.render_scale,float2(0.0))),dimensions-1u);
 return min(linear_depth(settings.near,texture_depth[texel]),DOF_MAX_DEPTH);
}

// Bevy's thin-lens circle of confusion, as a radius in half-size pixels.
float get_coc(float linear_depth) {
 return min(dof_max_coc(),settings.coc_scale*abs(linear_depth-settings.focus)/linear_depth);
}

// The frame's colour at frame position `position`, bilinear, read through
// finite_filtered: the sampler's filter where that is finite, else the
// same filter of the texels within the scene colour's bound.
float3 dof_input(float2 position) {
 let uv=position/float2(textureDimensions(input));
 let sampled=input.SampleLevel(sampler_linear_clamp, uv, 0.0);
 return max(float3(0.0),finite_filtered(input,sampled,uv,int2(0)).rgb);
}

// The frame's texel at `pixel`, edge texels beyond it, read through
// finite_scene_color.
float3 dof_input_texel(uint2 pixel) {
 let texel=min(pixel,textureDimensions(input)-1u);
 return max(float3(0.0),finite_scene_color(input[texel]).rgb);
}

float2 DepthCmp2(float depth,float closestTileDepth) {
 let d=1.5*(depth-closestTileDepth);
 let background=smoothstep(0.0,1.0,d);
 return float2(background,1.0-background);
}

static const float DOF_SINGLE_PIXEL_RADIUS=0.7071;
static const float DOF_PI=3.14159265358979;
float SampleAlpha(float sampleCoc) {
 let radius=max(sampleCoc,DOF_SINGLE_PIXEL_RADIUS);
 return 1.0/(DOF_PI*radius*radius);
}

// The share of the half-size image a pixel takes for its own circle of
// confusion: Filament's cocToAlpha, saturate(|coc| - MAX_IN_FOCUS_COC) in
// frame pixels, so none in focus and all of it from a half-size pixel.
float coc_to_alpha(float coc) {
 return saturate(2.0*(coc-DOF_IN_FOCUS_COC));
}

float SpreadToe(float offsetCoc,float spreadCmp) {
 return select(offsetCoc<=1.0, spreadCmp*spreadCmp, spreadCmp);
}
float SpreadCmp(float offsetCoc,float sampleCoc,float pixelToSampleUnitsScale) {
 return SpreadToe(offsetCoc,saturate(pixelToSampleUnitsScale*sampleCoc-offsetCoc+1.0));
}

// Wicked's disc: each sample's offset at the 4-ring radius 1, and its ring.
static const float3 disc[80] = {
 float3( 0.2310,-0.0957,1.0),float3(-0.2310, 0.0957,1.0),float3(-0.2310,-0.0957,1.0),float3( 0.2310, 0.0957,1.0),
 float3(-0.0957,-0.2310,1.0),float3( 0.0957, 0.2310,1.0),float3( 0.0957,-0.2310,1.0),float3(-0.0957, 0.2310,1.0),
 float3(-0.3536, 0.3536,2.0),float3( 0.3536,-0.3536,2.0),float3( 0.4619,-0.1913,2.0),float3(-0.4619, 0.1913,2.0),
 float3(-0.5000, 0.0000,2.0),float3( 0.5000, 0.0000,2.0),float3(-0.4619,-0.1913,2.0),float3( 0.4619, 0.1913,2.0),
 float3(-0.3536,-0.3536,2.0),float3( 0.3536, 0.3536,2.0),float3(-0.1913,-0.4619,2.0),float3( 0.1913, 0.4619,2.0),
 float3(-0.0000,-0.5000,2.0),float3( 0.0000, 0.5000,2.0),float3( 0.1913,-0.4619,2.0),float3(-0.1913, 0.4619,2.0),
 float3( 0.4566,-0.5950,3.0),float3(-0.4566, 0.5950,3.0),float3(-0.5950, 0.4566,3.0),float3( 0.5950,-0.4566,3.0),
 float3( 0.6929,-0.2870,3.0),float3(-0.6929, 0.2870,3.0),float3(-0.7436, 0.0979,3.0),float3( 0.7436,-0.0979,3.0),
 float3(-0.7436,-0.0979,3.0),float3( 0.7436, 0.0979,3.0),float3(-0.6929,-0.2870,3.0),float3( 0.6929, 0.2870,3.0),
 float3(-0.5950,-0.4566,3.0),float3( 0.5950, 0.4566,3.0),float3( 0.4566, 0.5950,3.0),float3(-0.4566,-0.5950,3.0),
 float3(-0.2870,-0.6929,3.0),float3( 0.2870, 0.6929,3.0),float3(-0.0979,-0.7436,3.0),float3( 0.0979, 0.7436,3.0),
 float3(-0.0979, 0.7436,3.0),float3( 0.0979,-0.7436,3.0),float3( 0.2870,-0.6929,3.0),float3(-0.2870, 0.6929,3.0),
 float3(-0.5556, 0.8315,4.0),float3( 0.5556,-0.8315,4.0),float3(-0.7071, 0.7071,4.0),float3( 0.7071,-0.7071,4.0),
 float3( 0.8315,-0.5556,4.0),float3(-0.8315, 0.5556,4.0),float3( 0.9239,-0.3827,4.0),float3(-0.9239, 0.3827,4.0),
 float3( 0.9808,-0.1951,4.0),float3(-0.9808, 0.1951,4.0),float3(-1.0000, 0.0000,4.0),float3( 1.0000, 0.0000,4.0),
 float3(-0.9808,-0.1951,4.0),float3( 0.9808, 0.1951,4.0),float3(-0.9239,-0.3827,4.0),float3( 0.9239, 0.3827,4.0),
 float3( 0.8315, 0.5556,4.0),float3(-0.8315,-0.5556,4.0),float3(-0.7071,-0.7071,4.0),float3( 0.7071, 0.7071,4.0),
 float3(-0.5556,-0.8315,4.0),float3( 0.5556, 0.8315,4.0),float3(-0.3827,-0.9239,4.0),float3( 0.3827, 0.9239,4.0),
 float3( 0.1951, 0.9808,4.0),float3(-0.1951,-0.9808,4.0),float3(-0.0000,-1.0000,4.0),float3( 0.0000, 1.0000,4.0),
 float3( 0.1951,-0.9808,4.0),float3(-0.1951, 0.9808,4.0),float3( 0.3827,-0.9239,4.0),float3(-0.3827, 0.9239,4.0),
};
static const uint ringSampleCount[5] = {0u,8u,24u,48u,80u};
static const float ringNormFactor[5] = {1.0,0.111111,0.040000,0.020408,0.012346};

// The threads of the tile pass's workgroup, which is one tile: one down
// each of its rows.
static const uint DOF_TILE_THREADS=32u;
// A tile's reduction: the bits of its threads' smallest depth and largest
// and smallest circle of confusion. None is negative, so the bits order as
// the values do.
groupshared Atomic<uint> dof_tile_min_depth;
groupshared Atomic<uint> dof_tile_max_coc;
groupshared Atomic<uint> dof_tile_min_coc;

// The tile pass: a tile's pixels' smallest depth and largest and smallest
// circle of confusion. Each thread takes the tile's pixels along
// DOF_TILESIZE / DOF_TILE_THREADS of its rows (rounded up, within the
// tile), as Wicked's horizontal pass takes a row, and the workgroup the
// smallest and largest of its threads'.
[shader("compute")]
[numthreads(1,DOF_TILE_THREADS,1)]
void dof_tiles(uint3 tile : SV_GroupID,uint index : SV_GroupIndex) {
 if (index==0u) {
  dof_tile_min_depth.store(asuint(DOF_MAX_DEPTH));
  dof_tile_max_coc.store(asuint(0.0));
  dof_tile_min_coc.store(asuint(1000000.0));
 }
 GroupMemoryBarrierWithGroupSync();
 let size=textureDimensions(input);
 let rows=(DOF_TILESIZE+DOF_TILE_THREADS-1u)/DOF_TILE_THREADS;
 var min_depth=DOF_MAX_DEPTH;
 var max_coc=0.0;
 var min_coc=1000000.0;
 for (var y=0u;y<rows;y+=1u) {
  for (var x=0u;x<DOF_TILESIZE;x+=1u) {
   let within=uint2(x,index*rows+y);
   let pixel=tile.xy*DOF_TILESIZE+within;
   if (all(within<uint2(DOF_TILESIZE)) && all(pixel<size)) {
    let depth=dof_depth(float2(pixel)+0.5);
    let coc=get_coc(depth);
    min_depth=min(min_depth,depth);
    max_coc=max(max_coc,coc);
    min_coc=min(min_coc,coc);
   }
  }
 }
 reduce_tile(index,asuint(min_depth),asuint(max_coc),asuint(min_coc));
 GroupMemoryBarrierWithGroupSync();
 if (index==0u) {
  output.Store(tile.xy, float4(
   asfloat(dof_tile_min_depth.load()),
   asfloat(dof_tile_max_coc.load()),
   asfloat(dof_tile_min_coc.load()),0.0));
 }
}

// Each tile's 3x3 neighbourhood.
[shader("compute")]
[numthreads(8,8,1)]
void dof_neighborhood(uint3 DTid : SV_DispatchThreadID) {
 if (any(DTid.xy>=textureDimensions(output))) {
  return;
 }
 let dimensions=int2(textureDimensions(tiles));
 var min_depth=DOF_MAX_DEPTH;
 var max_coc=0.0;
 var min_coc=1000000.0;
 for (var x=-1;x<=1;x+=1) {
  for (var y=-1;y<=1;y+=1) {
   let pixel=int2(DTid.xy)+int2(x,y);
   if (all(pixel>=int2(0)) && all(pixel<dimensions)) {
    let tile=tiles[pixel];
    min_depth=min(min_depth,tile.x);
    max_coc=max(max_coc,tile.y);
    min_coc=min(min_coc,tile.z);
   }
  }
 }
 output.Store(DTid.xy, float4(min_depth,max_coc,min_coc,0.0));
}

// The tile neighbourhood of half-size pixel `pixel`.
float4 dof_neighborhood_of(uint2 pixel) {
 return tiles[min(2u*pixel/DOF_TILESIZE,textureDimensions(tiles)-1u)];
}

// Presorts and prefilters each half-size pixel.
[shader("compute")]
[numthreads(8,8,1)]
void dof_prepass(uint3 DTid : SV_DispatchThreadID) {
 let pixel=DTid.xy;
 if (any(pixel>=textureDimensions(output))) {
  return;
 }
 // The half-size pixel's centre, in frame pixels: the corner its 2x2 share.
 let position=2.0*(float2(pixel)+0.5);
 let neighborhood=dof_neighborhood_of(pixel);
 // Wicked's point sample at the half-size pixel's centre: the frame pixel
 // below and right of that corner, whose depth the presort takes too.
 let center_color=dof_input_texel(2u*pixel+1u);
 var prefilter=center_color;
 // DEPTHOFFIELD_EARLYEXIT: nothing reaches the tile, and a tap on it
 // weighs nothing, as Wicked's cleared presort has it, whatever the
 // presort holds there.
 if (neighborhood.y<DOF_IN_FOCUS_COC) {
  output.Store(pixel, float4(prefilter,DOF_NO_TAP));
  return;
 }
 let mindepth=neighborhood.x;
 let center_depth=dof_depth(position+0.5);
 let coc=get_coc(center_depth);
 // Wicked's backgroundFactor and foregroundFactor, SampleAlpha(coc) times
 // each of these, are the gather's to form (dof_weights).
 let depthcmp=DepthCmp2(center_depth,mindepth);
 output_presort.Store(pixel, float4(depthcmp.x,0.0,0.0,0.0));
 // Wicked's `if (backgroundFactor < 1)`, always true (SampleAlpha is at
 // most 0.64), is left out. In half-size pixels:
 let ringScale=0.5*coc;
 for (var i=0u;i<DOF_PREFILTER_TAPS;i+=1u) {
  let sample_position=position+2.0*ringScale*disc[i].xy;
  let depth=dof_depth(sample_position);
  let color=dof_input(sample_position);
  let weight=saturate(abs(depth-center_depth)*2.0);
  prefilter+=lerp(color,center_color,weight);
 }
 prefilter*=ringNormFactor[1];
 output.Store(pixel, float4(prefilter,coc));
}

// The half-size texel at `position` (half-size pixels), edge texels beyond.
uint2 dof_texel(float2 position) {
 let dimensions=textureDimensions(texture_prefilter);
 return min(uint2(max(position,float2(0.0))),dimensions-1u);
}

// Wicked's presort weights of half-size texel `texel`, whose circle of
// confusion is `coc` (the prefilter's alpha): its SampleAlpha, split
// between the background and the foreground as the presort says; none for
// DOF_NO_TAP.
float2 dof_weights(uint2 texel,float coc) {
 let background=texture_presort[texel].r;
 let alpha=select(coc<0.0, 0.0, SampleAlpha(coc));
 return alpha*float2(background,1.0-background);
}

// The near and far gather of each half-size pixel.
[shader("compute")]
[numthreads(8,8,1)]
void dof_main(uint3 DTid : SV_DispatchThreadID) {
 let pixel=DTid.xy;
 let dimensions=textureDimensions(output);
 if (any(pixel>=dimensions)) {
  return;
 }
 let neighborhood=dof_neighborhood_of(pixel);
 let maxcoc=neighborhood.y;
 let center_prefilter=texture_prefilter[pixel];
 let center_color=center_prefilter.rgb;
 // DEPTHOFFIELD_EARLYEXIT: no foreground covers the tile, so its coverage
 // is 0 (Wicked's is 1).
 if (maxcoc<DOF_IN_FOCUS_COC) {
  output.Store(pixel, float4(center_color,0.0));
  return;
 }
 let ringCount=clamp(uint(floor(maxcoc)),1u,min(settings.rings,DOF_MAX_RINGS));
 let samples=ringSampleCount[ringCount];
 let spreadScale=float(ringCount)/maxcoc;
 // Ring k of ringCount at k/ringCount of maxcoc: the disc's ring k lies at
 // k/4 of its radius.
 let ringScale=float(DOF_MAX_RINGS)/float(ringCount)*maxcoc;
 let center=float2(pixel)+0.5;
 let uv_scale=1.0/float2(dimensions);
 float3 color = {};
 float alpha = {};
 // DEPTHOFFIELD_CHEAP: circles within a pixel of each other average.
 if (maxcoc-neighborhood.z<1.0) {
  color=center_color;
  for (var i=0u;i<DOF_MAX_SAMPLES;i+=1u) {
   if (i>=samples) {
    break;
   }
   let uv=(center+ringScale*disc[i].xy)*uv_scale;
   color+=texture_prefilter.SampleLevel(sampler_linear_clamp, uv, 0.0).rgb;
  }
  color*=ringNormFactor[ringCount];
  alpha=0.0;
 } else {
  let center_weights=dof_weights(pixel,center_prefilter.a);
  var background=center_weights.x*float4(center_color,1.0);
  var foreground=center_weights.y*float4(center_color,1.0);
  for (var i=0u;i<DOF_MAX_SAMPLES;i+=1u) {
   if (i>=samples) {
    break;
   }
   let offsetCoc=disc[i].z;
   let texel=dof_texel(center+ringScale*disc[i].xy);
   let prefilter=texture_prefilter[texel];
   let sample_color=float4(prefilter.rgb,1.0);
   let weights=dof_weights(texel,prefilter.a);
   let spreadCmp=SpreadCmp(offsetCoc,prefilter.a,spreadScale);
   background+=weights.x*spreadCmp*sample_color;
   foreground+=weights.y*spreadCmp*sample_color;
  }
  background=float4(background.rgb/max(0.00001,background.a),background.a);
  foreground=float4(foreground.rgb/max(0.00001,foreground.a),foreground.a);
  alpha=saturate(ringNormFactor[ringCount]/SampleAlpha(maxcoc)*foreground.a);
  color=lerp(background.rgb,foreground.rgb,alpha);
 }
 output.Store(pixel, float4(color,alpha));
}

float4 med3(float4 a,float4 b,float4 c) {
 return max(min(a,b),min(max(a,b),c));
}

// The median of each half-size pixel's 3x3 neighbourhood, colour and alpha
// apart (Smith 1996's network of three-element sorts).
[shader("compute")]
[numthreads(8,8,1)]
void dof_postfilter(uint3 DTid : SV_DispatchThreadID) {
 let pixel=DTid.xy;
 let dimensions=textureDimensions(output);
 if (any(pixel>=dimensions)) {
  return;
 }
 // An early-exit tile's pixels, which the composite shows none of, are
 // copied for the gathering tiles' border pixels to filter with.
 if (dof_neighborhood_of(pixel).y<DOF_IN_FOCUS_COC) {
  output.Store(pixel, texture_main[pixel]);
  return;
 }
 float4 p[9] = {};
 for (var i=0u;i<9u;i+=1u) {
  let offset=int2(int(i%3u)-1,int(i/3u)-1);
  let texel=clamp(int2(pixel)+offset,int2(0),int2(dimensions)-1);
  p[i]=texture_main[texel];
 }
 // Sort each row of three.
 for (var row=0u;row<3u;row+=1u) {
  let a=p[3u*row];
  let b=p[3u*row+1u];
  let c=p[3u*row+2u];
  p[3u*row]=min(min(a,b),c);
  p[3u*row+1u]=med3(a,b,c);
  p[3u*row+2u]=max(max(a,b),c);
 }
 // The largest of the rows' smallest, the smallest of their largest and
 // the median of their medians; their median is the nine's.
 let low=max(max(p[0],p[3]),p[6]);
 let high=min(min(p[2],p[5]),p[8]);
 let middle=med3(p[1],p[4],p[7]);
 output.Store(pixel, med3(low,middle,high));
}

// The focused frame: each frame pixel between its own colour and the
// half-size blur, by its circle of confusion past DOF_IN_FOCUS_COC
// (coc_to_alpha), or its neighbourhood's in front of what lies behind it.
[shader("compute")]
[numthreads(8,8,1)]
void dof_upsample(uint3 DTid : SV_DispatchThreadID) {
 let pixel=DTid.xy;
 if (any(pixel>=textureDimensions(output))) {
  return;
 }
 let position=float2(pixel)+0.5;
 let mindepth_maxcoc=tiles[min(pixel/DOF_TILESIZE,textureDimensions(tiles)-1u)];
 let mindepth=mindepth_maxcoc.x;
 let maxcoc=mindepth_maxcoc.y;
 let fullres=finite_scene_color(input[pixel]);
 // An early-exit tile is the frame's (Filament's trivial tile), whatever
 // coverage the filter carries in from the tile beside it.
 if (maxcoc<DOF_IN_FOCUS_COC) {
  output.Store(pixel, fullres);
  return;
 }
 let center_depth=dof_depth(position);
 let half_uv=0.5*position/float2(textureDimensions(texture_postfilter));
 let halfres=texture_postfilter.SampleLevel(sampler_linear_clamp, half_uv, 0.0);
 let alpha=halfres.a;
 let coc=get_coc(center_depth);
 let depthDelta=saturate(1.0-(center_depth-mindepth));
 let backgroundFactor=coc_to_alpha(coc);
 let foregroundFactor=lerp(maxcoc,backgroundFactor,depthDelta);
 let combinedFactor=saturate(lerp(backgroundFactor,foregroundFactor,alpha));
 output.Store(pixel, float4(lerp(fullres.rgb,halfres.rgb,combinedFactor),fullres.a));
}
