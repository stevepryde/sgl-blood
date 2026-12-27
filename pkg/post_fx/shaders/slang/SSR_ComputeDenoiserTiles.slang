// SPDX-License-Identifier: MIT OR Apache-2.0
// SGL's (PROVENANCE.md DFX-29, DFX-73): dilates the per-tile hit flags written
// by ComputeIntersectionCS and compacts active and retiring tiles into the
// denoiser's indirect tile list, as AMD FidelityFX SSSR lists tiles for its
// denoiser passes (sdk/include/FidelityFX/gpu/sssr/ffx_sssr_classify_tiles.h,
// https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK, revision
// c6efa6bf7f2027b3ec94f28578bb5965eabb9e55). No AMD code is copied.

#include "ScreenSpaceReflectionStructures.slang"
#include "SSR_Common.slang"
#ifndef SSR_OPTION_HALF_RESOLUTION
[[vk::constant_id(1)]] const bool SSR_OPTION_HALF_RESOLUTION = false;
#endif
#define SSR_WRITES_TILE_LIST 1
#include "SSR_TileLists.slang"

// The size of the reflections in tiles, and the half of the histories this
// frame writes.
struct DenoiserTilesConstants
{
    int2 Tiles;
    uint History;
    uint Padding0;
};
[[vk::binding(0, 0)]] ConstantBuffer<DenoiserTilesConstants> g_Constants;
[[vk::binding(1, 0)]] ConstantBuffer<ScreenSpaceReflectionAttribs> g_SSRAttribs;
[[vk::binding(2, 0)]] StructuredBuffer<uint> g_TileHits;
[[vk::binding(3, 0)]] RWStructuredBuffer<Atomic<uint>> g_TileList;
[[vk::binding(4, 0)]] RWStructuredBuffer<Atomic<uint>> g_TileDispatch;
// Per tile, which textures an active frame wrote in it and no retired one
// has cleared since: the histories' halves in bits 0 and 1, the resolved
// targets and the output in bit 2.
[[vk::binding(5, 0)]] RWStructuredBuffer<uint> g_TileHeld;

// Workgroup-local compaction eliminates 64x global atomic contention on
// g_TileList[0] and g_TileDispatch.
groupshared uint g_LocalTiles[64];
groupshared Atomic<uint> g_LocalCount;
groupshared uint g_GlobalBase;

// How far a confident hit reaches through the denoiser passes, in pixels
// along each axis, conservatively:
// - spatial reconstruction reads rays within SpatialReconstructionRadius
//   times a Poisson offset shorter than 1, rounded, a pixel. At half
//   resolution DFX-55 selects the containing 2x2 block, whose traced pixel
//   is at most one pixel beyond ceil(radius) in complete blocks. An odd
//   trailing row/column clamps to the preceding ray block, requiring the
//   existing two-pixel allowance;
// - temporal accumulation's 3×3 neighbourhood statistic, a pixel;
// - bilateral cleanup's kernel, int(min(2 sigma, Radius)) pixels, its Radius
//   at most 2.
int DenoiserReach()
{
    let Rounding = SSR_OPTION_HALF_RESOLUTION ? 2 : 1;
    // DFX-30: each at most its kernel's largest, so the dilation's loops end whatever the attributes hold.
    let Spatial = clamp(int(ceil(g_SSRAttribs.SpatialReconstructionRadius)), 0, SSR_SPATIAL_RECONSTRUCTION_MAX_RADIUS) + Rounding;
    let Bilateral = clamp(int(2.0 * g_SSRAttribs.BilateralCleanupSpatialSigmaFactor), 0, SSR_BILATERAL_MAX_RADIUS);
    return Spatial + 1 + Bilateral;
}

// Lists each tile a hit lies within DenoiserReach of, and each that no hit
// reaches any more but whose textures of this frame still hold an earlier
// active frame's, which the passes then clear (SSR_TILE_RETIRED): the half
// of the histories this frame writes and the targets every frame writes.
// The other half retires in the frame after, which writes it. One
// invocation per tile. Tiles more than TileReach apart are at least
// 8 TileReach + 1 pixels apart, beyond the reach.
[shader("compute")]
[numthreads(8, 8, 1)]
void DilateDenoiserTilesCS(uint3 Invocation : SV_DispatchThreadID,
                         uint LocalIndex : SV_GroupIndex)
{
    if (LocalIndex == 0u) {
        g_LocalCount.store(0u);
    }
    GroupMemoryBarrierWithGroupSync();

    let Tile = int2(Invocation.xy);
    if (all(Tile < g_Constants.Tiles)) {
        let TileReach = (DenoiserReach() + SSR_TILE_SIZE - 1) / SSR_TILE_SIZE;
        var Hits = 0u;
        for (var y = -TileReach; y <= TileReach; y++)
        {
            for (var x = -TileReach; x <= TileReach; x++)
            {
                let Neighbor = Tile + int2(x, y);
                if (all(Neighbor >= int2(0)) && all(Neighbor < g_Constants.Tiles)) {
                    Hits |= g_TileHits[Neighbor.y * g_Constants.Tiles.x + Neighbor.x];
                }
            }
        }
        let Index = Tile.y * g_Constants.Tiles.x + Tile.x;
        let Held = g_TileHeld[Index];
        let Written = (1u << g_Constants.History) | 4u;
        if (Hits != 0u) {
            let Slot = g_LocalCount.add(1u);
            g_LocalTiles[Slot] = Invocation.x | (Invocation.y << 16u);
            g_TileHeld[Index] = Held | Written;
        } else if ((Held & Written) != 0u) {
            let Slot = g_LocalCount.add(1u);
            g_LocalTiles[Slot] = Invocation.x | SSR_TILE_RETIRED | (Invocation.y << 16u);
            g_TileHeld[Index] = Held & ~Written;
        }
    }
    GroupMemoryBarrierWithGroupSync();

    let Count = g_LocalCount.load();
    if (LocalIndex == 0u && Count > 0u) {
        let Base = g_TileList[0].add(Count);
        g_GlobalBase = Base;
        let Last = Base + Count - 1u;
        g_TileDispatch[0].max(min(Last + 1u, SSR_TILES_PER_ROW));
        g_TileDispatch[1].max(Last / SSR_TILES_PER_ROW + 1u);
        g_TileDispatch[2].max(1u);
    }
    GroupMemoryBarrierWithGroupSync();

    if (LocalIndex < Count) {
        g_TileList[1 + g_GlobalBase + LocalIndex].store(g_LocalTiles[LocalIndex]);
    }
}
