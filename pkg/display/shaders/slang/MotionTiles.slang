// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
// The motion's tile maximum and its 3x3 tile neighbourhood maximum:
// Wicked Engine's motion blur tile passes, after Jimenez 2014 ("Next
// Generation Post Processing in Call of Duty: Advanced Warfare") and McGuire
// et al. 2012 ("A Reconstruction Filter for Plausible Motion Blur"). Motion
// blur (stages/motion_blur.wgsl) reduces its blur vectors with them at the
// scene size after antialiasing (view/motion_tiles.rs).
//
// Ports Wicked Engine 4323a33 WickedEngine/shaders/
// motionblur_tileMaxVelocity_horizontalCS.hlsl,
// motionblur_tileMaxVelocity_verticalCS.hlsl and
// motionblur_neighborhoodMaxVelocityCS.hlsl, MIT (../../LICENSE-wicked.txt).
// Changes:
// - One tile pass (motionblur_tileMaxVelocity), a workgroup a tile, reduces
//   the tile's pixels through workgroup memory, where Wicked's horizontal
//   and vertical passes reduce them through a target of the tile columns'
//   rows: the longest of the same velocities, without that target or its
//   pass, and a spread carried from each row's longest to the tile's once,
//   where the vertical pass carried it across each row's in turn
//   (D-175).
// - Velocities are the motion target's times `velocity_scale`, in pixels of
//   the frame being tiled: blur vectors for motion blur (the frame's size
//   times the shutter), the motion in pixels for the reach (the render
//   size). Wicked scales UV velocity by its strength and the reciprocal
//   resolution.
// - Each velocity is at most two tiles long, as McGuire et al. 2012 clamp
//   each velocity's radius to the tile size: a 3x3 tile neighbourhood
//   carries a velocity one tile. Wicked does not clamp.
// - Each tile texture holds the longest velocity in xy and, in z, its
//   spread: a bound on how far any of the tile's velocities lies from the
//   longest or its negation, whichever is nearer (motion_tile_merge). Wicked keeps the shortest velocity
//   in zw, and its blur takes a tile for one of even blur where the
//   lengths agree, which crossing blurs of one length pass; the spread is
//   at least that difference of lengths and is under a pixel only where
//   the blurs agree as vectors, up to sign, which the mirrored average
//   cannot tell apart (D-126). Tiles beyond the frame's edge are its edge
//   tiles, and samples beyond it its edge pixels.
// - Each loop runs a thread's rows of a tile's MOTIONBLUR_TILESIZE pixels
//   or a tile's 3x3 tiles, pipeline-overridable constants set from Rust
//   ones (AR-12).
struct MotionTiles {
 // Frame pixels per unit of the motion target.
 float2 velocity_scale;
 // The motion target's size over the frame's: motion texels per frame
 // pixel.
 float2 render_scale;
};
[[vk::binding(0, 0)]] ConstantBuffer<MotionTiles> motion_tiles;
[[vk::binding(1, 0)]] Texture2D<float4> texture_velocity;
// The frame being tiled, whose size the tiles cover.
[[vk::binding(3, 0)]] Texture2D<float4> input;
// The tile pass's result.
[[vk::binding(4, 0)]] Texture2D<float4> tiles;
// This pass's tiles.
[[vk::binding(5, 0)]] [format("rgba16f")] WTexture2D<float4> output;

// Frame pixels per tile side (shading/motion_tiles.rs TILE_SIZE).
[[vk::constant_id(0)]] const uint MOTIONBLUR_TILESIZE = 32u;

// The last pixel of the frame and the last texel of the motion target,
// which an invocation takes once for every velocity it reads.
struct MotionFrame {
 int2 last;
 uint2 motion_last;
};
MotionFrame motion_frame() {
 return MotionFrame(int2(textureDimensions(input))-1,textureDimensions(texture_velocity)-1u);
}

// The blur vector at `pixel` of `frame`, edge pixels beyond it, at most
// two tiles long.
float2 motionblur_velocity(int2 pixel,MotionFrame frame) {
 let frame_pixel=clamp(pixel,int2(0),frame.last);
 let texel=min(uint2((float2(frame_pixel)+0.5)*motion_tiles.render_scale),frame.motion_last);
 let velocity=texture_velocity[texel].xy*motion_tiles.velocity_scale;
 let longest=2.0*float(MOTIONBLUR_TILESIZE);
 return velocity*min(1.0,longest/max(length(velocity),1e-30));
}

// How far `a` lies from `b` or its negation, whichever is nearer: the
// mirrored average samples a velocity and its negation alike.
float motion_distance_up_to_sign(float2 a,float2 b) {
 return min(length(a-b),length(a+b));
}

// A tile's velocities as the passes reduce them: the longest, its length,
// and the spread, at least how far any velocity merged lies from the
// longest or its negation.
struct MotionTile {
 float2 longest;
 float longest_length;
 float spread;
};

// A tile that holds no velocity yet: its spread, far below any distance,
// stays below while the longest changes and gives way to the first merged.
MotionTile motion_tile_empty() {
 return MotionTile(float2(0.0),0.0,-1e30);
}

// `tile` with the velocities `longest` stands for, which lie within
// `spread` of it or its negation. A merged velocity lies within its own
// spread of its longest and so, by the triangle inequality the distance up
// to sign keeps, within that plus the distance between that longest and
// whatever the tile chooses as its longest: the spread is carried across
// each change of longest, never understated beyond binary16's rounding of
// what a pass stores. Velocities that are all one vector or its negation
// add nothing.
MotionTile motion_tile_merge(MotionTile tile,float2 longest,float spread) {
 var merged=tile;
 let magnitude=length(longest);
 if (magnitude>merged.longest_length) {
  merged.spread+=motion_distance_up_to_sign(merged.longest,longest);
  merged.longest=longest;
  merged.longest_length=magnitude;
 }
 merged.spread=max(merged.spread,spread+motion_distance_up_to_sign(longest,merged.longest));
 return merged;
}

void motion_tile_store(uint2 id,MotionTile tile) {
 output.Store(id, float4(tile.longest,tile.spread,0.0));
}

// The threads of the tile pass's workgroup, which is one tile: one down
// each of its rows.
static const uint MOTION_TILE_THREADS=32u;
// A tile's reduction. Workgroup memory starts at zero: no length, no
// thread, no spread. The bits of the longest of the threads' velocities'
// lengths, which order as the lengths do, since none is negative;
// MOTION_TILE_NO_THREAD less the index of the first thread holding a
// velocity of that length; that velocity; and the bits of the tile's
// spread, as the lengths.
groupshared Atomic<uint> motion_tile_length;
groupshared Atomic<uint> motion_tile_thread;
groupshared float2 motion_tile_longest;
groupshared Atomic<uint> motion_tile_spread;
static const uint MOTION_TILE_NO_THREAD=0xffffffffu;

// The tile pass: each tile's longest velocity and spread. Each thread
// merges a column (coalesced across X within each 32-thread SIMD group) down
// the tile's MOTIONBLUR_TILESIZE rows; the workgroup takes the longest of
// its threads' longest, the first thread's where several are as long, and
// merges every thread's into it, each carried to that longest once.
[shader("compute")]
[numthreads(MOTION_TILE_THREADS,1,1)]
void motionblur_tileMaxVelocity(uint3 id : SV_GroupID,uint index : SV_GroupIndex) {
 // Direct Metal does not zero threadgroup storage.
 if (index==0u) {
  motion_tile_length.store(0u);
  motion_tile_thread.store(0u);
  motion_tile_spread.store(0u);
 }
 GroupMemoryBarrierWithGroupSync();
 let frame=motion_frame();
 let cols=(MOTIONBLUR_TILESIZE+MOTION_TILE_THREADS-1u)/MOTION_TILE_THREADS;
 var tile=motion_tile_empty();
 for (var y=0u;y<MOTIONBLUR_TILESIZE;y+=1u) {
  for (var cx=0u;cx<cols;cx+=1u) {
   let within=uint2(cx*MOTION_TILE_THREADS+index,y);
   if (all(within<uint2(MOTIONBLUR_TILESIZE))) {
    let pixel=id.xy*MOTIONBLUR_TILESIZE+within;
    tile=motion_tile_merge(tile,motionblur_velocity(int2(pixel),frame),0.0);
   }
  }
 }
 let length_bits=asuint(tile.longest_length);
 motion_tile_length.max(length_bits);
 GroupMemoryBarrierWithGroupSync();
 if (length_bits==motion_tile_length.load()) {
  motion_tile_thread.max(MOTION_TILE_NO_THREAD-index);
 }
 GroupMemoryBarrierWithGroupSync();
 if (motion_tile_thread.load()==MOTION_TILE_NO_THREAD-index) {
  motion_tile_longest=tile.longest;
 }
 GroupMemoryBarrierWithGroupSync();
 // motion_tile_merge's spread for a tile whose longest is the
 // workgroup's: a thread that merged no pixel adds none.
 let spread=max(0.0,tile.spread+motion_distance_up_to_sign(tile.longest,motion_tile_longest));
 motion_tile_spread.max(asuint(spread));
 GroupMemoryBarrierWithGroupSync();
 if (index==0u) {
  output.Store(id.xy, float4(motion_tile_longest,asfloat(motion_tile_spread.load()),0.0));
 }
}

[shader("compute")]
[numthreads(8,8,1)]
void motionblur_neighborhoodMaxVelocity(uint3 DTid : SV_DispatchThreadID) {
 let dim=textureDimensions(output);
 if (any(DTid.xy>=dim)) {
  return;
 }
 var tile=motion_tile_empty();
 for (var x=-1;x<=1;x+=1) {
  for (var y=-1;y<=1;y+=1) {
   let neighbor=tiles[clamp(int2(DTid.xy)+int2(x,y),int2(0),int2(dim)-1)];
   tile=motion_tile_merge(tile,neighbor.xy,neighbor.z);
  }
 }
 motion_tile_store(DTid.xy,tile);
}
