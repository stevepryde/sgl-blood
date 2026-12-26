// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Dimensions.slang"
#include "ReflectionGbuffer.slang"
#include "Depth.slang"
#include "WorldCommon.slang"

// Classifies the tracing grid for world-space reflection rays: AMD
// FidelityFX SDK 1.1.4 (revision c6efa6bf7f2027b3ec94f28578bb5965eabb9e55,
// MIT, see LICENSE-amd-fidelityfx.txt), SSSR's ClassifyTiles
// (sdk/include/FidelityFX/gpu/sssr/ffx_sssr_classify_tiles.h) and
// PrepareIndirectArgs (ffx_sssr_prepare_indirect_args.h), dispatched as
// sdk/src/components/sssr/ffx_sssr.cpp 684–687 dispatches them: a workgroup a
// tile of tracing pixels, each deciding whether its receiver needs a ray,
// the rays compacted into the ray list with one count increment a
// workgroup, and the trace's indirect arguments from the count. Modified:
// translated to WGSL; workgroup atomics in place of wave intrinsics; one
// ray a tracing pixel (the trace already runs at a reduced resolution), so
// no samples per quad, no variance-guided tracing and no environment
// fallback, which composition supplies; a pixel needs a ray where
// world_trace_ray would trace one (its receiver traced, its
// fallback taking a share of it, as composition gives the fallback what
// the screen-space method's confidence times the roughness fade leaves,
// not under a blended receiver); unlisted
// pixels' trace targets are cleared to a miss here while listed pixels
// overwrite all three targets in world_trace; the ray list is
// a texture and its count reaches the trace through WorldParams (world.rs),
// since the trace's compute stage holds S3D-1's storage buffers already;
// the count is cleared each frame before the classification rather than
// reset here; the indirect dispatch runs in rows of WORLD_GROUP_ROW
// workgroups; and the denoiser's tile list, which FidelityFX SSSR fills
// with the tiles that hold a ray (ClassifyTiles' StoreDenoiserTile), holds
// every tile within a tile of one that does, since the denoise passes read
// their neighbours, and lists apart the tiles whose outputs hold an earlier
// frame's work, to be cleared (world_prepare_tiles).
// The screen-space method's result: a receiver whose lobe composition
// takes whole from the method, or an opaque one under a blended receiver
// (world_under_receiver), traces nothing.
[[vk::binding(5, 3)]] Texture2D<float4> world_screen_space;
[[vk::binding(10, 0)]] [format("rgba16f")] WTexture2D<float4> classify_indirect;
[[vk::binding(11, 0)]] [format("rgba16f")] WTexture2D<float4> classify_direction_pdf;
[[vk::binding(12, 0)]] [format("r32f")] WTexture2D<float4> classify_length;
[[vk::binding(13, 0)]] [format("r32ui")] WTexture2D<uint4> classify_rays;
// The rays listed, cleared each frame before the classification (world.rs),
// and the trace's indirect arguments.
// The denoiser's tiles listed and the indirect dispatches over them: a
// workgroup a tile for the resolve and the temporal pass, four for the
// upsample.
struct WorldRayCount {
 Atomic<uint> rays;
 uint groups[3];
 Atomic<uint> tiles;
 uint tile_groups[3];
 uint upsample_groups[3];
};
[[vk::binding(14, 0)]] RWStructuredBuffer<WorldRayCount> world_ray_count;

// Like Crystal (DFX-58), test the actual full-resolution candidate.
// Reject rough lobes from material alone before reading any other texture:
// an all-rough block visits all four candidates (#1136).
bool world_needs_ray(int2 pixel) {
 let material=gbuffer_material(world_material[pixel]);
 let roughness=gbuffer_traced_roughness(material,true);
 if (!specular_traces(roughness,world.traced)) {
  return false;
 }
 var confidence=0.;
 if (all(uint2(pixel)<textureDimensions(world_screen_space))) {
  confidence=world_screen_space[pixel].a;
 }
 let fade=specular_trace_fade(roughness,sqrt(world.traced),world.fade);
 if (specular_fallback_share(confidence,fade)<=0.001) {
  return false;
 }
 let depth=world_depth[pixel];
 let lit=gbuffer_lit(world_f0[pixel]);
 return world_traces(depth,lit,roughness) && !world_under_receiver(pixel,depth);
}
// Each tile's record of what its outputs hold: WORLD_TILE_HALF << h where
// the temporal pass's half h holds a frame's work, and
// WORLD_TILE_SINGLE where the resolve's and the upsample's targets do.
// Zero where they hold nothing, as on allocation.
[[vk::binding(16, 0)]] RWStructuredBuffer<uint> world_tile_state;
static const uint WORLD_TILE_HALF=1u;
static const uint WORLD_TILE_SINGLE=4u;
// The denoiser's tile list (world_pack_tile), WORLD_TILE_NONE past its end
// to the end of its last row of workgroups.
[[vk::binding(17, 0)]] RWStructuredBuffer<WorldTile> world_denoise_tiles;
groupshared Atomic<uint> tile_offsets[WORLD_OFFSET_WORDS];
groupshared Atomic<uint> tile_rays;
groupshared uint tile_base;
[shader("compute")]
[numthreads(WORLD_TILE,WORLD_TILE,1)]
void world_classify(uint3 id : SV_DispatchThreadID,uint3 group : SV_GroupID,uint lane : SV_GroupIndex) {
 if (lane==0u) { tile_rays.store(0u); }
 if (lane<WORLD_OFFSET_WORDS) { tile_offsets[lane].store(0u); }
 GroupMemoryBarrierWithGroupSync();
 let tracing=id.xy;
 var pixel=uint2(0u);
 var needs_ray=false;
 if (all(tracing<uint2(world.reduced.xy))) {
  // Try at most the four pixels in this block. On exhaustion leave the miss and the
  // zero offset (the first pixel for unlisted reconstruction, R-30).
  for(var i=0u;i<WORLD_BLOCK_PIXELS;i++) {
   let candidate=world_traced_pixel(tracing,i);
   if (world_needs_ray(candidate)) {
    pixel=uint2(candidate);
    needs_ray=true;
    break;
   }
  }
  // Listed pixels unconditionally overwrite all three targets in world_trace.
  if (!needs_ray) {
   classify_indirect.Store(tracing, float4(0.));
   classify_direction_pdf.Store(tracing, float4(0.));
   classify_length.Store(tracing, float4(0.));
  }
 }
 var slot=0u;
 if (needs_ray) {
  slot=tile_rays.add(1u);
  let bits=world_block_index(pixel%WORLD_DOWNSCALE);
  tile_offsets[lane/WORLD_BLOCKS_PER_WORD].or(bits<<world_offset_shift(lane));
 }
 GroupMemoryBarrierWithGroupSync();
 let tile=world_tile_index(group.xy);
 if (lane<WORLD_OFFSET_WORDS) {
  world_denoise_tiles[tile].offsets[lane]=tile_offsets[lane].load();
 }
 if (lane==0u) {
  let rays=tile_rays.load();
  if (rays>0u) {
   tile_base=world_ray_count[0].rays.add(rays);
  } else {
   tile_base=0u;
  }
  world_denoise_tiles[tile].rays=rays;
 }
 GroupMemoryBarrierWithGroupSync();
 let sharedValue = tile_base;
 GroupMemoryBarrierWithGroupSync();
 let base=sharedValue;
 if (needs_ray) {
  classify_rays.Store(world_ray_texel(base+slot), uint4(world_pack_ray(pixel),0u,0u,0u));
 }
}

// The denoiser's tile list, a thread a tile: a tile within a tile of one
// that holds a ray is denoised, its outputs recorded as holding this
// frame's work; another whose outputs still hold an earlier frame's (the
// temporal pass's half this frame writes, or the single targets) retires,
// its outputs cleared and recorded empty, so that a history read there
// finds no depth (the sky's 0, which disocclusion rejects), composition
// finds no world-space rays and no pass reads a stale neighbour. A tile
// that holds nothing is left out. The record is the outputs' own, not the
// stage's history's, so it holds whichever half a frame writes.
groupshared Atomic<uint> tiles_listed;
groupshared uint tiles_base;
// A tile and its neighbours on each side.
static const int WORLD_TILE_REACH=1;
[shader("compute")]
[numthreads(WORLD_TRACE_THREADS,1,1)]
void world_prepare_tiles(uint3 id : SV_DispatchThreadID,uint lane : SV_GroupIndex) {
 if (lane==0u) { tiles_listed.store(0u); }
 GroupMemoryBarrierWithGroupSync();
 let grid=world_tile_grid();
 var entry=WORLD_TILE_NONE;
 if (id.x<grid.x*grid.y) {
  let tile=uint2(id.x%grid.x,id.x/grid.x);
  var near_rays=false;
  for(var y=-WORLD_TILE_REACH;y<=WORLD_TILE_REACH;y++) {
   for(var x=-WORLD_TILE_REACH;x<=WORLD_TILE_REACH;x++) {
    let near=int2(tile)+int2(x,y);
    if (all(near>=int2(0)) && all(near<int2(grid)) && world_denoise_tiles[world_tile_index(uint2(near))].rays!=0u) {
     near_rays=true;
    }
   }
  }
  let written=(WORLD_TILE_HALF<<world.halfValue)|WORLD_TILE_SINGLE;
  let state=world_tile_state[id.x];
  if (near_rays) {
   world_tile_state[id.x]=state|written;
   entry=world_pack_tile(tile,false);
  } else if ((state&written)!=0u) {
   world_tile_state[id.x]=state&~written;
   entry=world_pack_tile(tile,true);
  }
 }
 var slot=0u;
 if (entry!=WORLD_TILE_NONE) {
  slot=tiles_listed.add(1u);
 }
 GroupMemoryBarrierWithGroupSync();
 if (lane==0u) {
  let listed=tiles_listed.load();
  if (listed>0u) {
   tiles_base=world_ray_count[0].tiles.add(listed);
  } else {
   tiles_base=0u;
  }
 }
 GroupMemoryBarrierWithGroupSync();
 let sharedValue = tiles_base;
 GroupMemoryBarrierWithGroupSync();
 let base=sharedValue;
 if (entry!=WORLD_TILE_NONE) {
  world_denoise_tiles[base+slot].entry=entry;
 }
}

// `groups` workgroups in rows of WORLD_GROUP_ROW.
uint[3] world_rows(uint groups) {
 return {min(groups,WORLD_GROUP_ROW),(groups+WORLD_GROUP_ROW-1u)/WORLD_GROUP_ROW,1u};
}
// The trace's indirect dispatch, a workgroup each WORLD_TRACE_THREADS
// listed rays, and the denoise passes', a workgroup a listed tile for the
// resolve and the temporal pass and four for the upsample, each in rows of
// WORLD_GROUP_ROW; the tile list's end marked to the end of its last row
// (world_denoise_entry), at most a row's entries (AR-12).
[shader("compute")]
[numthreads(1,1,1)]
void world_prepare_rays() {
 let rays=min(world_ray_count[0].rays.load(),uint(world.reduced.x)*uint(world.reduced.y));
 world_ray_count[0].groups=world_rows((rays+WORLD_TRACE_THREADS-1u)/WORLD_TRACE_THREADS);
 let grid=world_tile_grid();
 let tiles=min(world_ray_count[0].tiles.load(),grid.x*grid.y);
 world_ray_count[0].tile_groups=world_rows(tiles);
 world_ray_count[0].upsample_groups=world_rows(tiles*4u);
 let end=min(tiles+WORLD_GROUP_ROW,world_tile_capacity());
 for(var entry=tiles;entry<end;entry++) {
  world_denoise_tiles[entry].entry=WORLD_TILE_NONE;
 }
}

[[vk::binding(0, 7)]] StructuredBuffer<uint> sgl_sizes;
uint world_tile_capacity() {
 __target_switch {
  // Each tile consists of two uints and four offset words, with no header.
  case metal: return sgl_sizes[0] / (4u * (2u + WORLD_OFFSET_WORDS));
  default:
   uint count, stride;
   world_denoise_tiles.GetDimensions(count, stride);
   return count;
 }
}
