// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/PostProcess/ScreenSpaceReflection/private/SSR_ComputeStencilMaskAndExtractRoughness.fx
// and SSR_ComputeDownsampledStencilMask.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.
// PROVENANCE.md DFX-72: compute passes that write one mask texture in place
// of the roughness target and the depth attachment, and list the 8x8 tiles of
// rays that hold a pixel to trace (DFX-73), in the ray textures' resolution:
// the mask pass itself at full resolution, and a pass of its own
// (ListHalfResolutionRayTilesCS) at half resolution, in place of upstream's
// half-resolution mask.

#include "ScreenSpaceReflectionStructures.slang"
#include "SSR_Common.slang"

#if SSR_LISTS_HALF_RESOLUTION
// PROVENANCE.md DFX-62: the full-resolution eligibility mask.
[[vk::binding(0, 0)]] Texture2D<float4> g_TextureMask;
[[vk::binding(1, 0)]] SamplerState g_LinearClamp;
#else
// cbuffer cbScreenSpaceReflectionAttribs
[[vk::binding(0, 0)]] ConstantBuffer<ScreenSpaceReflectionAttribs> g_SSRAttribs;

[[vk::binding(1, 0)]] Texture2D<float4> g_TextureMaterialParameters;
[[vk::binding(2, 0)]] DepthTexture2D g_TextureDepth;
#if SSR_OPTION_COMPACT_FORMATS
[[vk::binding(3, 0)]] [format("rg8")] WTexture2D<float4> g_OutputMask;
#else
[[vk::binding(3, 0)]] [format("rgba8")] WTexture2D<float4> g_OutputMask;
#endif
#endif

#if !SSR_OPTION_HALF_RESOLUTION || SSR_LISTS_HALF_RESOLUTION
#define SSR_WRITES_TILE_LIST 1
#include "SSR_TileLists.slang"

// The tiles of rays, and per tile whether the ray textures hold anything but
// zeros in it.
[[vk::binding(4, 0)]] RWStructuredBuffer<Atomic<uint>> g_TileList;
[[vk::binding(5, 0)]] RWStructuredBuffer<Atomic<uint>> g_TileDispatch;
[[vk::binding(6, 0)]] RWStructuredBuffer<uint> g_RayTilesHeld;
[[vk::binding(7, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputRadiance;
[[vk::binding(8, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputRayDirectionPDF;

groupshared Atomic<uint> g_Eligible;

uint RayTileIndex(uint2 Tile)
{
    let TilesX = (dimensions(g_OutputRadiance).x + SSR_TILE_SIZE - 1u) / SSR_TILE_SIZE;
    return Tile.y * TilesX + Tile.x;
}

// Lists the workgroup's tile where an invocation found a pixel to trace;
// else its rays, which no pass then writes, are zero, as upstream's cleared
// targets hold where it traces none (DFX-23). `Held` is g_RayTilesHeld's
// word as it was before the pass.
void ListRayTile(uint2 Tile, uint2 Ray, uint LocalIndex, uint Held)
{
    let Traced = g_Eligible.load() != 0u;
    if (LocalIndex == 0u) {
        if (Traced) {
            ListTile(Tile, 0u);
        }
        g_RayTilesHeld[RayTileIndex(Tile)] = (Traced ? 1u : 0u);
    }
    if (!Traced && Held != 0u && all(Ray < dimensions(g_OutputRadiance))) {
        g_OutputRadiance.Store(Ray, float4(0.0));
        g_OutputRayDirectionPDF.Store(Ray, float4(0.0));
    }
}

#endif

#if SSR_LISTS_HALF_RESOLUTION
// DFX-58: a ray's 2x2 block is traced where any of its pixels is eligible: a
// rough or background neighbour cannot veto a reflective surface. The
// intersection traces no pixel outside that block, so the row and column an
// odd size leaves over list no tile.
[shader("compute")]
[numthreads(SSR_TILE_SIZE, SSR_TILE_SIZE, 1)]
void ListHalfResolutionRayTilesCS(uint3 WorkGroup : SV_GroupID,
                                uint3 Invocation : SV_DispatchThreadID,
                                uint LocalIndex : SV_GroupIndex)
{
    if (LocalIndex == 0u) { g_Eligible.store(0u); }
    GroupMemoryBarrierWithGroupSync();
    let Held = g_RayTilesHeld[RayTileIndex(WorkGroup.xy)];
    if (all(Invocation.xy < dimensions(g_OutputRadiance))) {
        let Corner = float2(2u * Invocation.xy + 1u) / float2(dimensions(g_TextureMask));
        if (any(g_TextureMask.GatherGreen(g_LinearClamp, Corner) > float4(0.5))) {
            g_Eligible.or(1u);
        }
    }
    AllMemoryBarrierWithGroupSync();
    ListRayTile(WorkGroup.xy, Invocation.xy, LocalIndex, Held);
}
#else
// The material's roughness as it is stored; negative where the caller has
// the pixel untraced (PROVENANCE.md DFX-71).
float LoadStoredRoughness(int2 PixelCoord)
{
    let MaterialParams = HlslLoad(g_TextureMaterialParameters, PixelCoord, 0);
    let RoughnessSelector = float4(
        (g_SSRAttribs.RoughnessChannel == 0u ? 1.0 : 0.0),
        (g_SSRAttribs.RoughnessChannel == 1u ? 1.0 : 0.0),
        (g_SSRAttribs.RoughnessChannel == 2u ? 1.0 : 0.0),
        (g_SSRAttribs.RoughnessChannel == 3u ? 1.0 : 0.0));
    return dot(MaterialParams, RoughnessSelector);
}

float LoadDepth(int2 PixelCoord)
{
    return HlslLoadDepth(g_TextureDepth, PixelCoord, 0);
}

[shader("compute")]
[numthreads(SSR_TILE_SIZE, SSR_TILE_SIZE, 1)]
void ComputeStencilMaskAndExtractRoughnessCS(uint3 WorkGroup : SV_GroupID,
                                           uint3 Invocation : SV_DispatchThreadID,
                                           uint LocalIndex : SV_GroupIndex)
{
#if SSR_OPTION_HALF_RESOLUTION == 0
    if (LocalIndex == 0u) { g_Eligible.store(0u); }
    GroupMemoryBarrierWithGroupSync();
    let Held = g_RayTilesHeld[RayTileIndex(WorkGroup.xy)];
#endif
    let Pixel = int2(Invocation.xy);
#if defined(SGL_NATIVE_SPIRV) && !SSR_OPTION_HALF_RESOLUTION
    // The ray and mask sizes coincide here. Query only the ray image so
    // SPIRV-Cross avoids duplicate size overloads for unorm and float UAVs.
    let MaskSize = dimensions(g_OutputRadiance);
#else
    let MaskSize = dimensions(g_OutputMask);
#endif
    if (all(Invocation.xy < MaskSize)) {
        let Stored = LoadStoredRoughness(Pixel);
        var Roughness = max(Stored, 0.0);
        if (g_SSRAttribs.IsRoughnessPerceptual == 0u) {
            Roughness = sqrt(Roughness);
        }
        let Eligible = Stored >= 0.0
            && IsReflectionSample(Roughness, LoadDepth(Pixel), g_SSRAttribs.RoughnessThreshold, g_SSRAttribs.FarPlaneDepth);
        g_OutputMask.Store(Pixel, float4(Roughness, (Eligible ? 1.0 : 0.0), 0.0, 1.0));
#if SSR_OPTION_HALF_RESOLUTION == 0
        if (Eligible) {
            g_Eligible.or(1u);
        }
#endif
    }
#if SSR_OPTION_HALF_RESOLUTION == 0
    AllMemoryBarrierWithGroupSync();
    ListRayTile(WorkGroup.xy, Invocation.xy, LocalIndex, Held);
#endif
}
#endif
