// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/PostProcess/ScreenSpaceReflection/private/SSR_ComputeHierarchicalDepthBuffer.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.
// PROVENANCE.md DFX-72: two compute dispatches in place of upstream's draw a
// mip. The hierarchy stores mips 1..top_mip (mip 0 is read directly from the
// scene depth buffer), so the first dispatch (SSR_HIERARCHY_FIRST) reduces the
// depth buffer directly to mips 1 to 3 (8x8 workgroup over 16x16 source
// texels), and the second reduces mip 3 to mips 4 to 6. Each uses a zero-loop
// 2x2 fast path whenever its three source levels are even (e.g. 1080p, 720p,
// 1440p, 4K) and falls back to upstream's 2..3-wide odd footprint otherwise.
// No more than three storage textures a stage (WebGPU's limit is four), and no
// atomic counter (SGL D-181).

#include "ScreenSpaceReflectionStructures.slang"
#include "SSR_Common.slang"

[[vk::binding(0, 0)]] ConstantBuffer<SSRConstants> g_SSR;
// Level K of a dispatch is the hierarchy's mip SSR_HIERARCHY_SOURCE_MIP + K.
#if SSR_HIERARCHY_FIRST
#define SSR_HIERARCHY_SOURCE_MIP 0
[[vk::binding(1, 0)]] DepthTexture2D g_TextureSource;
#else
#define SSR_HIERARCHY_SOURCE_MIP 3
[[vk::binding(1, 0)]] Texture2D<float4> g_TextureSource;
#endif
[[vk::binding(3, 0)]] [format("r32f")] WTexture2D<float4> g_Level1;
[[vk::binding(4, 0)]] [format("r32f")] WTexture2D<float4> g_Level2;
[[vk::binding(5, 0)]] [format("r32f")] WTexture2D<float4> g_Level3;

// Each workgroup outputs 8x8 texels of level 1, 4x4 of level 2 and 2x2 of
// level 3. On odd dimensions, level 3's 2x2 texels reach at most 5x5 of
// level 2 and 11x11 of level 1.
groupshared float g_Depth1[121];
groupshared float g_Depth2[25];

int2 LevelSize(uint Level)
{
    return int2(g_SSR.DepthHierarchyMips[min(SSR_HIERARCHY_SOURCE_MIP + Level, g_SSR.DepthHierarchyTopMip)].xy);
}

// Whether the hierarchy has a texel `Texel` of level `Level`.
bool HasTexel(int2 Texel, uint Level)
{
    return SSR_HIERARCHY_SOURCE_MIP + Level <= g_SSR.DepthHierarchyTopMip && all(Texel < LevelSize(Level));
}

float LoadSource(int2 Texel)
{
#if SSR_HIERARCHY_FIRST
    return g_TextureSource.Load(int3(Texel, 0));
#else
    return g_TextureSource.Load(int3(Texel, 0)).x;
#endif
}

float ReduceSourceOdd(int2 Texel, int2 Size0)
{
    let Remapped = 2 * Texel;
    let Footprint = int2(2) + (Size0 & int2(1));
    var MinDepth: float = DepthFarPlane;
    for (var y = 0; y < 3; y++)
    {
        for (var x = 0; x < 3; x++)
        {
            if (x < Footprint.x && y < Footprint.y) {
                MinDepth = ClosestDepth(MinDepth, LoadSource(ClampScreenCoord(Remapped + int2(x, y), Size0)));
            }
        }
    }
    return MinDepth;
}

float ReduceShared1Odd(int2 Texel, int2 Origin1, int2 Size1)
{
    let Remapped = 2 * Texel;
    let Footprint = int2(2) + (Size1 & int2(1));
    var MinDepth: float = DepthFarPlane;
    for (var y = 0; y < 3; y++)
    {
        for (var x = 0; x < 3; x++)
        {
            if (x < Footprint.x && y < Footprint.y) {
                let Local = ClampScreenCoord(Remapped + int2(x, y), Size1) - Origin1;
                MinDepth = ClosestDepth(MinDepth, g_Depth1[Local.y * 11 + Local.x]);
            }
        }
    }
    return MinDepth;
}

float ReduceShared2Odd(int2 Texel, int2 Origin2, int2 Size2)
{
    let Remapped = 2 * Texel;
    let Footprint = int2(2) + (Size2 & int2(1));
    var MinDepth: float = DepthFarPlane;
    for (var y = 0; y < 3; y++)
    {
        for (var x = 0; x < 3; x++)
        {
            if (x < Footprint.x && y < Footprint.y) {
                let Local = ClampScreenCoord(Remapped + int2(x, y), Size2) - Origin2;
                MinDepth = ClosestDepth(MinDepth, g_Depth2[Local.y * 5 + Local.x]);
            }
        }
    }
    return MinDepth;
}

[shader("compute")]
[numthreads(8, 8, 1)]
void ComputeHierarchicalDepthBufferCS(uint3 WorkGroup : SV_GroupID,
                                    uint3 LocalId : SV_GroupThreadID,
                                    uint LocalIndex : SV_GroupIndex)
{
    let Group = int2(WorkGroup.xy);
    let LocalXY = int2(LocalId.xy);
    let Size0 = LevelSize(0u);
    let Size1 = LevelSize(1u);
    let Size2 = LevelSize(2u);
    let Origin1 = 8 * Group;
    let Origin2 = 4 * Group;
    let Origin3 = 2 * Group;

    // Uniform across the entire dispatch: when all three source levels have even
    // sides, every reduction is an exact 2x2 quad with no halo beyond 8x8.
    let AllEven = ((Size0.x | Size0.y | Size1.x | Size1.y | Size2.x | Size2.y) & 1) == 0;
    if (AllEven) {
        let Texel1 = Origin1 + LocalXY;
        if (HasTexel(Texel1, 1u)) {
            let Base0 = 2 * Texel1;
            let D00 = LoadSource(Base0);
            let D10 = LoadSource(Base0 + int2(1, 0));
            let D01 = LoadSource(Base0 + int2(0, 1));
            let D11 = LoadSource(Base0 + int2(1, 1));
            let Depth1 = ClosestDepth(ClosestDepth(D00, D10), ClosestDepth(D01, D11));
            g_Depth1[LocalXY.y * 11 + LocalXY.x] = Depth1;
            g_Level1.Store(Texel1, float4(Depth1));
        }
        GroupMemoryBarrierWithGroupSync();

        if (LocalXY.x < 4 && LocalXY.y < 4) {
            let Texel2 = Origin2 + LocalXY;
            if (HasTexel(Texel2, 2u)) {
                let Base1 = 2 * LocalXY;
                let Row0 = Base1.y * 11 + Base1.x;
                let Row1 = Row0 + 11;
                let Depth2 = ClosestDepth(
                    ClosestDepth(g_Depth1[Row0], g_Depth1[Row0 + 1]),
                    ClosestDepth(g_Depth1[Row1], g_Depth1[Row1 + 1]));
                g_Depth2[LocalXY.y * 5 + LocalXY.x] = Depth2;
                g_Level2.Store(Texel2, float4(Depth2));
            }
        }
        GroupMemoryBarrierWithGroupSync();

        if (LocalXY.x < 2 && LocalXY.y < 2) {
            let Texel3 = Origin3 + LocalXY;
            if (HasTexel(Texel3, 3u)) {
                let Base2 = 2 * LocalXY;
                let Row0 = Base2.y * 5 + Base2.x;
                let Row1 = Row0 + 5;
                let Depth3 = ClosestDepth(
                    ClosestDepth(g_Depth2[Row0], g_Depth2[Row0 + 1]),
                    ClosestDepth(g_Depth2[Row1], g_Depth2[Row1 + 1]));
                g_Level3.Store(Texel3, float4(Depth3));
            }
        }
        return;
    }

    let Local = int(LocalIndex);
    let Extent2 = int2(4) + (Size2 & int2(1));
    let Extent1 = 2 * Extent2 + (Size1 & int2(1));

    // At most 11x11 = 121 texels of level 1: two passes of 64 invocations.
    for (var Pass = 0; Pass < 2; Pass++)
    {
        let Index = Local + 64 * Pass;
        if (Index < Extent1.x * Extent1.y) {
            let At = int2(Index % Extent1.x, Index / Extent1.x);
            let Texel1 = Origin1 + At;
            if (HasTexel(Texel1, 1u)) {
                let Depth1 = ReduceSourceOdd(Texel1, Size0);
                g_Depth1[At.y * 11 + At.x] = Depth1;
                if (all(At < int2(8))) {
                    g_Level1.Store(Texel1, float4(Depth1));
                }
            }
        }
    }
    GroupMemoryBarrierWithGroupSync();

    if (Local < Extent2.x * Extent2.y) {
        let At = int2(Local % Extent2.x, Local / Extent2.x);
        let Texel2 = Origin2 + At;
        if (HasTexel(Texel2, 2u)) {
            let Depth2 = ReduceShared1Odd(Texel2, Origin1, Size1);
            g_Depth2[At.y * 5 + At.x] = Depth2;
            if (all(At < int2(4))) {
                g_Level2.Store(Texel2, float4(Depth2));
            }
        }
    }
    GroupMemoryBarrierWithGroupSync();

    if (LocalXY.x < 2 && LocalXY.y < 2) {
        let Texel3 = Origin3 + LocalXY;
        if (HasTexel(Texel3, 3u)) {
            g_Level3.Store(Texel3, float4(ReduceShared2Odd(Texel3, Origin2, Size2)));
        }
    }
}
