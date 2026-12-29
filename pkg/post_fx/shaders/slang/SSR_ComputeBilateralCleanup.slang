// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/PostProcess/ScreenSpaceReflection/private/SSR_ComputeBilateralCleanup.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.

#include "ScreenSpaceReflectionStructures.slang"
#include "BasicStructures.slang"
#include "SSR_Common.slang"
#include "SSR_TileLists.slang"

// cbuffer cbCameraAttribs
[[vk::binding(0, 0)]] ConstantBuffer<CameraAttribs> g_Camera;

// cbuffer cbScreenSpaceReflectionAttribs, with the spatial weights (DFX-70).
[[vk::binding(1, 0)]] ConstantBuffer<SSRConstants> g_SSR;

[[vk::binding(2, 0)]] DepthTexture2D g_TextureDepth;
[[vk::binding(3, 0)]] Texture2D<float4> g_TextureNormal;
// PROVENANCE.md DFX-62, DFX-72: the roughness and eligibility mask.
[[vk::binding(4, 0)]] Texture2D<float4> g_TextureMask;

[[vk::binding(5, 0)]] Texture2D<float4> g_TextureRadiance;
[[vk::binding(6, 0)]] Texture2D<float4> g_TextureVariance;
// PROVENANCE.md DFX-29, DFX-73: the tiles the denoiser passes work on.
[[vk::binding(7, 0)]] StructuredBuffer<uint> g_TileList;

[[vk::binding(8, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputRadiance;

// A workgroup's tile and the SSR_BILATERAL_MAX_RADIUS pixels around it its
// kernels reach: their radiance, and their world normal and camera Z.
static const int SSR_BILATERAL_SIDE = SSR_TILE_SIZE + 2 * SSR_BILATERAL_MAX_RADIUS;
static const int SSR_BILATERAL_PIXELS = SSR_BILATERAL_SIDE * SSR_BILATERAL_SIDE;
groupshared float4 g_Radiances[SSR_BILATERAL_PIXELS];
groupshared float4 g_Surfaces[SSR_BILATERAL_PIXELS];
// PROVENANCE.md DFX-74: the change of camera Z, as a share of it, that is no
// evidence of another surface: far above a 32-bit depth's rounding.
static const float SSR_BILATERAL_DEPTH_TOLERANCE = 1e-4;
// Whether a pixel of the tile has a kernel.
groupshared Atomic<uint> g_AnyFiltered;

// A pixel's depth, no farther than the far plane: a projection without one
// (DFX-71) has no camera Z to take a difference with at the depth buffer's
// own far plane.
float LoadDepth(int2 PixelCoord)
{
    let Depth = g_TextureDepth.Load(int3(PixelCoord, 0));
    return SSR_OPTION_INVERTED_DEPTH ? max(Depth, max(g_SSR.Attribs.FarPlaneDepth, 1e-30))
                                     : min(Depth, DepthFarPlane - g_SSR.Attribs.FarPlaneDepth);
}

// PROVENANCE.md DFX-70: exp(-0.5 r^2 / Sigma^2) at a tap `Offset` away, which the host computed
// for each squared distance the kernel reaches (SSRConstants::BilateralSpatialWeights): 0, 1, 2,
// 4, 5 and 8 are its entries 0 to 5.
float SpatialWeight(int2 Offset)
{
    // Integer dot would require a packed 4x8-bit operation on D3D12.
    let DistanceSq = Offset.x * Offset.x + Offset.y * Offset.y;
    let Entry = DistanceSq - (DistanceSq >= 4 ? 1 : 0) - (DistanceSq >= 8 ? 2 : 0);
    return g_SSR.BilateralSpatialWeights[Entry / 4][Entry % 4];
}

// PROVENANCE.md DFX-70: pow(x, SSR_BILATERAL_SIGMA_NORMAL) for x in [0, 1], the 128th power
// as seven squarings.
float NormalWeight(float CosAngle)
{
    let W1 = max(0.0, CosAngle);
    let W2 = W1 * W1;
    let W4 = W2 * W2;
    let W8 = W4 * W4;
    let W16 = W8 * W8;
    let W32 = W16 * W16;
    let W64 = W32 * W32;
    return W64 * W64;
}

// The kernel of a pixel: its radius, 0 where it keeps its own radiance.
int KernelRadius(float Roughness, float Variance)
{
    let RoughnessTarget = saturate(float(SSR_BILATERAL_ROUGHNESS_FACTOR) * Roughness);
    let Radius = lerp(0.0, (Variance > SSS_BILATERAL_VARIANCE_ESTIMATE_THRESHOLD ? float(SSR_BILATERAL_MAX_RADIUS) : 0.0), RoughnessTarget);
    let Sigma = g_SSR.Attribs.BilateralCleanupSpatialSigmaFactor;
    // DFX-30: at most SSR_BILATERAL_MAX_RADIUS, so the loops end whatever Sigma holds.
    let EffectiveRadius = clamp(int(min(2.0 * Sigma, Radius)), 0, SSR_BILATERAL_MAX_RADIUS);
    return (Variance > SSR_BILATERAL_VARIANCE_EXIT_THRESHOLD ? EffectiveRadius : 0);
}

int CellIndex(int2 Local)
{
    return (Local.y + SSR_BILATERAL_MAX_RADIUS) * SSR_BILATERAL_SIDE + Local.x + SSR_BILATERAL_MAX_RADIUS;
}

float LoadCameraZ(int2 Local)
{
    return g_Surfaces[CellIndex(Local)].w;
}

float MinMod(float a, float b)
{
    // Opposing slopes mark a ridge or groove, not a plane to extrapolate.
    if (!((a > 0.0 && b > 0.0) || (a < 0.0 && b < 0.0))) { return 0.0; }
    return abs(a) < abs(b) ? a : b;
}

// Use the gentler one-sided slope on each axis so a depth cliff inside
// a 2x2 quad does not become the receiver's slope.
float2 GradCameraZ(int2 Local)
{
    let CenterZ = LoadCameraZ(Local);
    let dX = MinMod(LoadCameraZ(Local + int2(1, 0)) - CenterZ, CenterZ - LoadCameraZ(Local - int2(1, 0)));
    let dY = MinMod(LoadCameraZ(Local + int2(0, 1)) - CenterZ, CenterZ - LoadCameraZ(Local - int2(0, 1)));
    return float2(dX, dY);
}

float4 Filter(int2 Local, int EffectiveRadius)
{
    let GradCamZ = GradCameraZ(Local);
    let Surface = g_Surfaces[CellIndex(Local)];
    let ToleranceZ = SSR_BILATERAL_DEPTH_TOLERANCE * abs(Surface.w);
    // Match spatial reconstruction's 2% depth scale, independent of tap distance.
    let ScaleZ = SSR_BILATERAL_SIGMA_DEPTH * (0.02 * abs(Surface.w) + ToleranceZ);
    var ColorSum = float4(0.0, 0.0, 0.0, 0.0);
    var WeightSum = 0.0f;
    for (var x = -EffectiveRadius; x <= EffectiveRadius; x++)
    {
        for (var y = -EffectiveRadius; y <= EffectiveRadius; y++)
        {
            let Cell = CellIndex(Local + int2(x, y));
            let Sampled = g_Surfaces[Cell];
            let WeightS = SpatialWeight(int2(x, y));
            let ExpectedZ = Surface.w + dot(float2(float(x), float(y)), GradCamZ);
            let ResidualZ = abs(Sampled.w - ExpectedZ);
            let WeightZ = exp(-ResidualZ / ScaleZ);
            let WeightN = NormalWeight(dot(Surface.xyz, Sampled.xyz));
            let Weight = WeightS * WeightN * WeightZ;

            WeightSum += Weight;
            ColorSum  += Weight * g_Radiances[Cell];
        }
    }
    return ColorSum / max(WeightSum, 1.0e-6f);
}

// Dispatched over the tiles of the denoiser's list.
[shader("compute")]
[numthreads(SSR_TILE_SIZE, SSR_TILE_SIZE, 1)]
void ComputeBilateralCleanupCS(uint3 WorkGroup : SV_GroupID,
                             uint3 LocalId : SV_GroupThreadID,
                             uint LocalIndex : SV_GroupIndex)
{
    if (LocalIndex == 0u) { g_AnyFiltered.store(0u); }
    GroupMemoryBarrierWithGroupSync();
    let Tile = LoadListedTile(WorkGroup);
    let Size = int2(dimensions(g_OutputRadiance));
    let Local = int2(LocalId.xy);
    let Pixel = Tile.Origin + Local;
    let Inside = all(Pixel < Size);

    var Eligible = false;
    var EffectiveRadius = 0;
    if (Tile.Active && Inside) {
        let Mask = HlslLoad(g_TextureMask, Pixel, 0);
        Eligible = IsMaskedReflectionSample(Mask);
        if (Eligible) {
            EffectiveRadius = KernelRadius(Mask.r, HlslLoad(g_TextureVariance, Pixel, 0).x);
        }
        if (EffectiveRadius > 0) {
            g_AnyFiltered.or(1u);
        }
    }
    GroupMemoryBarrierWithGroupSync();

    // The surfaces and radiance the kernels reach, where the tile has one.
    if (g_AnyFiltered.load() != 0u) {
        // SSR_BILATERAL_PIXELS texels among the workgroup's 64 invocations.
        for (var Index = int(LocalIndex); Index < SSR_BILATERAL_PIXELS; Index += SSR_TILE_SIZE * SSR_TILE_SIZE)
        {
            let Cell = int2(Index % SSR_BILATERAL_SIDE, Index / SSR_BILATERAL_SIDE);
            let Location = ClampScreenCoord(Tile.Origin + Cell - SSR_BILATERAL_MAX_RADIUS, Size);
            // DFX-62: a neighbor counts where the mask traced it. One it did
            // not holds no normal, whose weight is zero.
            var NormalWS = float3(0.0);
            if (IsMaskedReflectionSample(g_TextureMask.Load(int3(Location, 0)))) {
                NormalWS = g_TextureNormal.Load(int3(Location, 0)).xyz;
            }
            g_Surfaces[Index] = float4(NormalWS, DepthToCameraZ(LoadDepth(Location), g_Camera.mProj));
            g_Radiances[Index] = g_TextureRadiance.Load(int3(Location, 0));
        }
    }
    GroupMemoryBarrierWithGroupSync();

    if ((Tile.Active || Tile.Retired) && Inside) {
        // DFX-29: every radiance in an inactive tile's reach is zero, and so
        // is the output of one, a retired tile's written here once.
        var RadianceResult = float4(0.0);
        if (EffectiveRadius > 0) {
            RadianceResult = Filter(Local, EffectiveRadius);
        } else if (Eligible) {
            RadianceResult = g_TextureRadiance.Load(int3(Pixel, 0));
        }
        // DFX-17: the transition fades premultiplied radiance with its confidence.
        g_OutputRadiance.Store(Pixel, RadianceResult * g_SSR.Attribs.AlphaInterpolation);
    }
}
