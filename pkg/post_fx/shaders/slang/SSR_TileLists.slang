// SPDX-License-Identifier: MIT OR Apache-2.0
// SGL's (PROVENANCE.md DFX-29, DFX-73): the lists of 8x8 tiles the passes
// dispatch over, as AMD FidelityFX SSSR's ClassifyTiles lists tiles for its
// intersection and denoiser passes
// (sdk/include/FidelityFX/gpu/sssr/ffx_sssr_classify_tiles.h,
// https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK, revision
// c6efa6bf7f2027b3ec94f28578bb5965eabb9e55). No AMD code is copied.
// SSR_TILE_SIZE, the side of a tile in pixels, is a shader macro whose owner
// is the host's TILE_SIZE (screen_space_reflection.rs).

#ifndef _SSR_TILE_LISTS_FXH_
#define _SSR_TILE_LISTS_FXH_

// A list is dispatched a workgroup a tile in rows of this many, so no
// dimension of the dispatch nears WebGPU's 65535 workgroups at any size.
#define SSR_TILES_PER_ROW 64
// A listed tile is its column in bits 0-14, its row in bits 16-31, and
// whether it is retired: in no pass's reach any more, but still holding what
// an earlier frame wrote there, which the passes replace with what an
// inactive tile holds.
#define SSR_TILE_RETIRED 32768u


#ifdef SSR_WRITES_TILE_LIST

// Lists a tile in the includer's g_TileList and dispatches it in
// g_TileDispatch, both cleared at the start of the frame's passes.
void ListTile(uint2 Tile, uint Flags)
{
    let Index = g_TileList[0].add(1u);
    g_TileList[1 + Index].store(Tile.x | Flags | (Tile.y << 16u));
    g_TileDispatch[0].max(min(Index + 1u, SSR_TILES_PER_ROW));
    g_TileDispatch[1].max(Index / SSR_TILES_PER_ROW + 1u);
    g_TileDispatch[2].max(1u);
}
#else

struct ListedTile
{
    // Its first pixel.
    int2 Origin;
    // Whether the pass works on it.
    bool Active;
    bool Retired;
};

// The tile of the includer's g_TileList a workgroup works on: neither
// active nor retired past the end of the list's last row.
ListedTile LoadListedTile(uint3 WorkGroup)
{
    let Index = WorkGroup.y * SSR_TILES_PER_ROW + WorkGroup.x;
    if (Index >= g_TileList[0]) {
        return ListedTile(int2(0), false, false);
    }
    let Packed = g_TileList[1 + Index];
    let Retired = (Packed & SSR_TILE_RETIRED) != 0u;
    return ListedTile(int2(uint2(Packed & 0x7FFFu, Packed >> 16u)) * SSR_TILE_SIZE, !Retired, Retired);
}
#endif

#endif // _SSR_TILE_LISTS_FXH_
