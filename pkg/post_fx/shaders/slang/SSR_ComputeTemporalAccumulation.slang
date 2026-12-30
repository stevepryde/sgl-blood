// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/PostProcess/ScreenSpaceReflection/private/SSR_ComputeTemporalAccumulation.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (../../LICENSE-diligentfx.txt).
// Modified: translated from HLSL via WGSL to Slang; see ../../PROVENANCE.md.
// DFX-63 takes the surface's previous depth from its depth motion and orders
// the fallback search from the reprojected position outwards, as AMD's
// FFX_DNSR_Reflections_PickReprojection (FidelityFX-Denoiser d7dfecb, MIT) and Wicked Engine's
// ssr_temporalCS do.

#include "ScreenSpaceReflectionStructures.slang"
#include "SSR_Common.slang"
#include "SSR_TileLists.slang"
#include "BasicStructures.slang"

#include "SSR_Reprojection.slang"

[[vk::binding(2, 0)]] Texture2D<float4> g_TextureMotion;
// PROVENANCE.md DFX-72: the current variance, the source's motion
// disagreement and the resolved (hit) depth in R, G and B.
[[vk::binding(3, 0)]] Texture2D<float4> g_TextureCurrVarianceDepth;
// PROVENANCE.md DFX-62, DFX-72: the roughness and eligibility mask.
[[vk::binding(4, 0)]] Texture2D<float4> g_TextureMask;

[[vk::binding(5, 0)]] Texture2D<float4> g_TextureCurrRadiance;

// PROVENANCE.md DFX-65: the caller's previous depth buffer, a depth texture.
[[vk::binding(7, 0)]] DepthTexture2D g_TexturePrevDepth;
[[vk::binding(8, 0)]] Texture2D<float4> g_TexturePrevRadiance;
[[vk::binding(9, 0)]] Texture2D<float4> g_TexturePrevVariance;

// WGSL: g_TexturePrevDepth_sampler is only declared upstream (depth is loaded).
[[vk::binding(10, 0)]] SamplerState g_TexturePrevRadiance_sampler;
// PROVENANCE.md DFX-29, DFX-73: the tiles the denoiser passes work on.
[[vk::binding(12, 0)]] StructuredBuffer<uint> g_TileList;
// PROVENANCE.md DFX-49: 1 on a frame whose histories were reset (DFX-12).
[[vk::binding(13, 0)]] ConstantBuffer<uint> g_HistoryReset;
// PROVENANCE.md DFX-63: this frame's depth, which the depth motion starts from.
[[vk::binding(14, 0)]] DepthTexture2D g_TextureDepth;
[[vk::binding(15, 0)]] Texture2D<float4> g_TextureNormal;

[[vk::binding(16, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputRadiance;
#if SSR_OPTION_COMPACT_FORMATS
[[vk::binding(17, 0)]] [format("r16f")] WTexture2D<float4> g_OutputVariance;
#else
[[vk::binding(17, 0)]] [format("r32f")] WTexture2D<float4> g_OutputVariance;
#endif

// The radiance of a workgroup's tile and of SSR_STATISTIC_RADIUS pixels
// around it, which ComputePixelStatistic's neighbourhoods reach.
#define SSR_STATISTIC_RADIUS 1
static const int SSR_STATISTIC_SIDE = SSR_TILE_SIZE + 2 * SSR_STATISTIC_RADIUS;
static const int SSR_STATISTIC_PIXELS = SSR_STATISTIC_SIDE * SSR_STATISTIC_SIDE;
groupshared float4 g_CurrRadiance[SSR_STATISTIC_PIXELS];

struct ProjectionDesc
{
    float4 Color;
    float2 PrevCoord;
    bool IsSuccess;
};

struct PixelStatistic
{
    float4 Mean;
    float4 Variance;
    float4 StdDev;
};

struct Accumulation
{
    float4 Radiance;
    float Variance;
};

// PROVENANCE.md DFX-63: the surface's own depth in the previous camera's
// device depth. Where the motion's depth motion is valid (W > 0) it is the
// surface's view Z now plus that motion (previous minus current view Z,
// NRD's viewZprev = viewZ + motion.z), which holds the surface's own
// movement as well as the camera's, so a surface the camera follows keeps
// its depth; on or behind the previous camera's plane it is that camera's
// near-plane depth, which ComputeReprojection rejects (DFX-32). Elsewhere it
// is the surface's depth reprojected through the cameras (ReprojectDepth,
// DFX-70), which moves the surface with the camera alone, as TAA's adaptive
// test falls back to it. `Depth` is the pixel's own depth.
float LoadExpectedPrevDepth(int2 PixelCoord, float Depth, float2 DepthMotion)
{
    if (!(DepthMotion.y > 0.0)) {
        let UV = (float2(PixelCoord) + 0.5) * cbCameraAttribs.g_CurrCamera.f4ViewportSize.zw;
        return ReprojectDepth(UV, Depth, cbCameraAttribs.mCurrClipToPrevClip, cbCameraAttribs.g_PrevCamera.fNearPlaneDepth);
    }
    let PrevProj = cbCameraAttribs.g_PrevCamera.mProj;
    let PrevCamZ = DepthToCameraZ(Depth, cbCameraAttribs.g_CurrCamera.mProj) + DepthMotion.x;
    if (!(PrevProj[2][3] * PrevCamZ + PrevProj[3][3] > 0.0)) {
        return cbCameraAttribs.g_PrevCamera.fNearPlaneDepth;
    }
    return CameraZToDepth(PrevCamZ, PrevProj);
}

float LoadPrevDepth(int2 PixelCoord)
{
    return LoadPreviousDepth(g_TexturePrevDepth, PixelCoord);
}

// The current radiance `Offset` pixels from the pixel `Local` of the tile.
float4 LoadCurrRadiance(int2 Local, int2 Offset)
{
    let Cell = Local + Offset + SSR_STATISTIC_RADIUS;
    return g_CurrRadiance[Cell.y * SSR_STATISTIC_SIDE + Cell.x];
}

float4 LoadPrevRadiance(int2 PixelCoord)
{
    return HlslLoad(g_TexturePrevRadiance, PixelCoord, 0);
}

float LoadPrevVariance(int2 PixelCoord)
{
    return HlslLoad(g_TexturePrevVariance, PixelCoord, 0).x;
}

float4 SamplePrevRadianceLinear(float2 PixelCoord)
{
    let Texcoord = PixelCoord * cbCameraAttribs.g_CurrCamera.f4ViewportSize.zw;
    return g_TexturePrevRadiance.SampleLevel(g_TexturePrevRadiance_sampler, Texcoord, 0.0);
}

// PROVENANCE.md DFX-72: when adapter-specific storage formats are available,
// variance is R16Float (filterable in hardware, 2 B/px); otherwise R32Float
// (4 B/px, filtered manually because core WebGPU does not filter R32Float).
#if SSR_OPTION_COMPACT_FORMATS
float SamplePrevVarianceLinear(float2 PixelCoord)
{
    let Texcoord = PixelCoord * cbCameraAttribs.g_CurrCamera.f4ViewportSize.zw;
    return g_TexturePrevVariance.SampleLevel(g_TexturePrevRadiance_sampler, Texcoord, 0.0).x;
}
#else
float SamplePrevVarianceLinear(float2 PixelCoord)
{
    int4 FetchCoords = {};
    float4 Weights = {};
    GetBilinearSamplingInfoUC(PixelCoord, int2(dimensions(g_TexturePrevVariance)), FetchCoords, Weights);
    return dot(Weights, float4(LoadPrevVariance(FetchCoords.xy), LoadPrevVariance(FetchCoords.zy),
                                  LoadPrevVariance(FetchCoords.xw), LoadPrevVariance(FetchCoords.zw)));
}
#endif

// TODO: Use normals to compute disocclusion
// Welford's online algorithm:
// https://en.wikipedia.org/wiki/Algorithms_for_calculating_variance
PixelStatistic ComputePixelStatistic(int2 Local)
{
    PixelStatistic Desc = {};
    var M1 = float4(0.0, 0.0, 0.0, 0.0);
    var M2 = float4(0.0, 0.0, 0.0, 0.0);

    for (var x = -SSR_STATISTIC_RADIUS; x <= SSR_STATISTIC_RADIUS; x++)
    {
        for (var y = -SSR_STATISTIC_RADIUS; y <= SSR_STATISTIC_RADIUS; y++)
        {
            let SampleColor = LoadCurrRadiance(Local, int2(x, y));

            M1 += SampleColor;
            M2 += SampleColor * SampleColor;
        }
    }

    Desc.Mean = M1 / 9.0;
    Desc.Variance = (M2 / 9.0) - (Desc.Mean * Desc.Mean);
    Desc.StdDev = sqrt(max(Desc.Variance, float4(0.0f)));
    return Desc;
}

// Whether the fallback search's bilinear corner at `FetchCoord` holds the
// surface: its previous depth agrees with `CurrCamZ` to half the threshold.
bool SearchCornerPasses(int2 FetchCoord, float2 JitterDeltaPixels, float CurrCamZ)
{
    return PreviousDepthAgrees(g_TexturePrevDepth, float2(FetchCoord) + 0.5 + JitterDeltaPixels, CurrCamZ, SSR_DISOCCLUSION_HALF_REL_LIMIT);
}

// PROVENANCE.md DFX-70: SearchCornerPasses of a corner, once. The nine
// search positions are the reprojected one and its neighbours, whole pixels
// apart, so their bilinear corners lie on the 4x4 grid of fetch coordinates
// from `Origin`, and each of those that two to four positions share is
// tested once: bit y * 4 + x of `Known` says whether Origin + (x, y) was
// tested and of `Passed` whether it passed. The result depends on the
// coordinate alone, so it is the test's own; a corner off the grid (a
// clamped one) is tested where it is read.
float SearchCornerWeight(int2 FetchCoord, int2 Origin, inout uint Known, inout uint Passed,
                      float2 JitterDeltaPixels, float CurrCamZ)
{
    let Cell = FetchCoord - Origin;
    if (any(Cell < int2(0)) || any(Cell > int2(3))) {
        return (SearchCornerPasses(FetchCoord, JitterDeltaPixels, CurrCamZ) ? 1.0 : 0.0);
    }
    let Bit = 1u << uint(Cell.y * 4 + Cell.x);
    if ((Known & Bit) == 0u) {
        Known |= Bit;
        if (SearchCornerPasses(FetchCoord, JitterDeltaPixels, CurrCamZ)) {
            Passed |= Bit;
        }
    }
    return ((Passed & Bit) != 0u ? 1.0 : 0.0);
}

// PrevColor is the history already sampled at PrevPos (PROVENANCE.md DFX-66).
ProjectionDesc ComputeReprojection(float2 PrevPos, float4 PrevColor, float CurrDepth)
{
    let Curr = cbCameraAttribs.g_CurrCamera;
    let Prev = cbCameraAttribs.g_PrevCamera;
    let NdcToPixels = F3NDC_XYZ_TO_UVD_SCALE.xy * Curr.f4ViewportSize.xy;
    let JitterDeltaPixels = (Prev.f2Jitter - Curr.f2Jitter) * NdcToPixels;

    // DFX-43, DFX-63: CurrDepth is the surface's expected depth in the
    // previous camera (LoadExpectedPrevDepth).
    let CurrCamZ = DepthToCameraZ(CurrDepth, Prev.mProj);

    ProjectionDesc Desc = {};

    {
        Desc.PrevCoord = PrevPos;
        Desc.Color     = PrevColor;
        Desc.IsSuccess = PreviousDepthAgrees(g_TexturePrevDepth, PrevPos + JitterDeltaPixels, CurrCamZ, SSR_DISOCCLUSION_REL_LIMIT);
    }

    let DepthDim = int2(dimensions(g_TextureDepth));
    if (!Desc.IsSuccess)
    {
        // DFX-70: the corners' tests, each made once (SearchCornerWeight).
        let Origin = int2(floor(PrevPos - 0.5)) - int2(1);
        var Known = 0u;
        var Passed = 0u;
        var BestWeights     = float4(0.0, 0.0, 0.0, 0.0);
        var BestFetchCoords = int4(0, 0, 0, 0);
        var BestTotalWeight = 0.0;

        // PROVENANCE.md DFX-63: the reprojected position first, then its
        // four edge neighbours, then its corners, and only a strictly better
        // weight replaces the best so far, so a tie keeps the nearer
        // position, as AMD's and Wicked's searches keep their reprojected
        // one. Upstream's rows from -1 took the upper-left neighbour on a
        // uniform surface. Nine positions: a fixed list, no data extends it.
        static const float2 SearchOffsets[9] = {
            float2(0.0, 0.0),
            float2(0.0, -1.0), float2(-1.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
            float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0), float2(1.0, 1.0),
        };
        static const float BestTotalWeightEarlyExitThreshold = 0.9;
        for (var i = 0; i < 9; i++)
        {
            let Location = PrevPos + SearchOffsets[i];

            int4 FetchCoords = {};
            float4 Weights = {};
            GetBilinearSamplingInfoUC(Location, DepthDim, FetchCoords, Weights);

            Weights.x *= SearchCornerWeight(FetchCoords.xy, Origin, Known, Passed, JitterDeltaPixels, CurrCamZ);
            Weights.y *= SearchCornerWeight(FetchCoords.zy, Origin, Known, Passed, JitterDeltaPixels, CurrCamZ);
            Weights.z *= SearchCornerWeight(FetchCoords.xw, Origin, Known, Passed, JitterDeltaPixels, CurrCamZ);
            Weights.w *= SearchCornerWeight(FetchCoords.zw, Origin, Known, Passed, JitterDeltaPixels, CurrCamZ);

            let TotalWeight = dot(Weights, float4(1.0, 1.0, 1.0, 1.0));
            if (TotalWeight > BestTotalWeight)
            {
                BestTotalWeight = TotalWeight;
                BestWeights     = Weights;
                BestFetchCoords = FetchCoords;
                Desc.PrevCoord  = Location;
            }

            if (BestTotalWeight > BestTotalWeightEarlyExitThreshold) {
                break;
            }
        }

        Desc.IsSuccess = BestTotalWeight > 0.1;
        if (Desc.IsSuccess)
        {
            Desc.Color = (
                LoadPrevRadiance(BestFetchCoords.xy) * BestWeights.x +
                LoadPrevRadiance(BestFetchCoords.zy) * BestWeights.y +
                LoadPrevRadiance(BestFetchCoords.xw) * BestWeights.z +
                LoadPrevRadiance(BestFetchCoords.zw) * BestWeights.w
            ) / BestTotalWeight;
        }
    }

    Desc.IsSuccess = Desc.IsSuccess && IsInsideScreen_f2(Desc.PrevCoord, Curr.f4ViewportSize.xy);
    // PROVENANCE.md DFX-32: a surface the previous camera could not see (its
    // reprojected depth at or nearer than that camera's near plane) has no
    // history.
    Desc.IsSuccess = Desc.IsSuccess && !IsAtOrNearerThanNearPlane(CurrDepth, Prev.fNearPlaneDepth, Prev.fFarPlaneDepth);
    return Desc;
}

// The previous plane is measured at the history sample that passed depth
// testing. A mirror image translates twice the plane's offset along N.
// A plane sliding tangentially remains the same plane.
float VirtualPlaneSupport(float2 Position, float Depth, float HitDepth, float2 RasterHit, float2 SampleOffset)
{
    let Curr = cbCameraAttribs.g_CurrCamera;
    let Prev = cbCameraAttribs.g_PrevCamera;
    let SamplePixel = int2(RasterHit);
    let OldDepth = LoadPrevDepth(SamplePixel);
    let N = HlslLoad(g_TextureNormal, int2(Position), 0).xyz;
    if (IsPreviousBackground(OldDepth) || !(abs(dot(N, N) - 1.0) <= SSR_NORMAL_LENGTH_SQ_TOLERANCE)) { return 0.0; }
    let UV = Position * Curr.f4ViewportSize.zw;
    let CurrentWS = InvProjectPosition(float3(UV, Depth), Curr.mViewProjInv);
    let OldUV = (float2(SamplePixel) + 0.5) * Prev.f4ViewportSize.zw;
    let OldWS = InvProjectPosition(float3(OldUV, OldDepth), Prev.mViewProjInv);
    let Normal = normalize(N);
    let Translation = 2.0 * dot(OldWS - CurrentWS, Normal) * Normal;
    let HitClip = float4(TexUVToNormalizedDeviceXY(UV), DepthToNormalizedDeviceZ(HitDepth), 1.0);
    let InvW = max((mul(HitClip, Curr.mViewProjInv)).w, 0.0);
    let Before = mul(HitClip, cbCameraAttribs.mCurrClipToPrevClip);
    let After = Before + InvW * (mul(float4(Translation, 0.0), Prev.mViewProj));
    if (!(Before.w > 0.0 && After.w > 0.0)) { return 0.0; }
    let Offset = (After.xy / After.w - Before.xy / Before.w) * F3NDC_XYZ_TO_UVD_SCALE.xy * Prev.f4ViewportSize.xy;
    return PixelFootprintOverlap(SampleOffset, Offset);
}

// Compare in the storage format of the virtual depth (DFX-59).
bool SeparateHit(float HitDepth, float SurfaceDepth)
{
    return SSR_OPTION_INVERTED_DEPTH
        ? RoundToBinary16(HitDepth) != RoundToBinary16(SurfaceDepth)
        : HitDepth != SurfaceDepth;
}

// The histories of the pixel `Pixel`, the pixel `Local` of the workgroup's tile.
Accumulation Accumulate(int2 Pixel, int2 Local)
{
    let Position = float2(Pixel) + 0.5;
    let Current = LoadCurrRadiance(Local, int2(0));
    // PROVENANCE.md DFX-49: a reset history is no history, as where reprojection fails: the
    // frame takes the current radiance, as TAA's resolve does on a reset. DFX-70: nothing of
    // the history is read then.
    if (g_HistoryReset != 0u) {
        return Accumulation(Current, 1.0);
    }

    // Secondary reprojection based on ray lengths:
    // https://www.ea.com/seed/news/seed-dd18-presentation-slides-raytracing (Slide 45)
    // The variance (R), the source's motion disagreement (G) and the hit's depth (B).
    let CurrVarianceDepth = HlslLoad(g_TextureCurrVarianceDepth, Pixel, 0);
    let HitDepth = CurrVarianceDepth.b;
    let CurrentLuminance = Luminance(Current.rgb);
    let Motion = NdcMotion(HlslLoad(g_TextureMotion, Pixel, 0));
    let Curr = cbCameraAttribs.g_CurrCamera;
    let Prev = cbCameraAttribs.g_PrevCamera;
    let NdcToPixels = F3NDC_XYZ_TO_UVD_SCALE.xy * Curr.f4ViewportSize.xy;
    let PixelStat = ComputePixelStatistic(Local);
    let ColorMin = PixelStat.Mean - SSR_TEMPORAL_VARIANCE_GAMMA * PixelStat.StdDev;
    let ColorMax = PixelStat.Mean + SSR_TEMPORAL_VARIANCE_GAMMA * PixelStat.StdDev;
    let SurfaceDepth = HlslLoadDepth(g_TextureDepth, Pixel, 0);
    var EffectiveHitDepth = HitDepth;
    var HasSeparateHit = SeparateHit(HitDepth, SurfaceDepth);
    // Where the clamp admits neighbouring light, reproject the miss fringe
    // at the nearest virtual surface. Its depth need not follow the mirror's slope.
    if (Current.a <= 0.0 && !HasSeparateHit && any(ColorMax > float4(0.0))) {
        var BestHit = DepthFarPlane;
        for (var dy = -1; dy <= 1; dy++) {
            for (var dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0) { continue; }
                if (LoadCurrRadiance(Local, int2(dx, dy)).a <= 0.0) { continue; }
                let Q = ClampScreenCoord(Pixel + int2(dx, dy), int2(Curr.f4ViewportSize.xy));
                let NHit = HlslLoad(g_TextureCurrVarianceDepth, Q, 0).b;
                let NSurf = HlslLoadDepth(g_TextureDepth, Q, 0);
                if (SeparateHit(NHit, NSurf)) {
                    BestHit = ClosestDepth(BestHit, NHit);
                    HasSeparateHit = true;
                }
            }
        }
        if (HasSeparateHit) { EffectiveHitDepth = BestHit; }
    }

    // Both bilinear history reads use the stable Diligent history grid. For
    // projection, add the current jitter before unprojecting and remove the
    // previous jitter when returning to that grid.
    let PrevIncidentPoint = Position - Motion.xy * NdcToPixels;
    let PrevReflectionHit = PreviousCameraPixel(Position + Curr.f2Jitter * NdcToPixels, EffectiveHitDepth)
                            - Prev.f2Jitter * NdcToPixels;

    // PROVENANCE.md DFX-57: a clamp-to-edge sample outside the previous
    // viewport is not a candidate, even when its luminance fits better.
    // This also excludes DFX-31's behind-camera sentinel.
    let IncidentInside = IsInsideScreen_f2(PrevIncidentPoint, cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy);
    let HitInside = IsInsideScreen_f2(PrevReflectionHit, cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy);
    // Compare receiver motion on the raster grid, and the two possible
    // history locations on the stable grid.
    let StaticSurface = PreviousCameraPixel(Position, SurfaceDepth);
    let MeasuredSurface = PreviousMotionPixel(Position, Motion.xy);
    let StaticOverlap = PixelFootprintOverlap(MeasuredSurface, StaticSurface);
    let HitIncidentOverlap = PixelFootprintOverlap(PrevIncidentPoint, PrevReflectionHit);
    let SourceWeight = 1.0 - CurrVarianceDepth.g;
    var UseIncidentPoint = !HitInside || (IncidentInside && !HasSeparateHit);
    var PrevColor = float4(0.0);
    if (UseIncidentPoint) {
        if (IncidentInside) {
            PrevColor = SamplePrevRadianceLinear(PrevIncidentPoint);
        }
    } else if (!IncidentInside || (StaticOverlap > 0.5 && HitIncidentOverlap <= 0.0 && SourceWeight > 0.5)) {
        // A static mirror cannot carry a separated stationary image at
        // the velocity of the mirror surface.
        PrevColor = SamplePrevRadianceLinear(PrevReflectionHit);
    } else {
        let PrevColorIncidentPoint = SamplePrevRadianceLinear(PrevIncidentPoint);
        let PrevColorReflectionHit = SamplePrevRadianceLinear(PrevReflectionHit);
        let PrevDistanceIncidentPoint = abs(Luminance(PrevColorIncidentPoint.rgb) - CurrentLuminance);
        let PrevDistanceReflectionHit = abs(Luminance(PrevColorReflectionHit.rgb) - CurrentLuminance);
        UseIncidentPoint = PrevDistanceIncidentPoint < PrevDistanceReflectionHit;
        PrevColor = (UseIncidentPoint ? PrevColorIncidentPoint : PrevColorReflectionHit);
    }
    let PrevCoord = (UseIncidentPoint ? PrevIncidentPoint : PrevReflectionHit);
    let ExpectedPrevDepth = LoadExpectedPrevDepth(Pixel, SurfaceDepth, Motion.zw);
    let Reprojection = ComputeReprojection(PrevCoord, PrevColor, ExpectedPrevDepth);

    Accumulation Output = {};
    if (Reprojection.IsSuccess)
    {
        let PrevRadiance = clamp(Reprojection.Color, ColorMin, ColorMax);
        let PrevVariance = SamplePrevVarianceLinear(Reprojection.PrevCoord);
        // A moving receiver can still carry valid history when its reflected
        // image follows it. Otherwise measure how much of the previous pixel the
        // camera alone would have covered. An offscreen alternative supplies no
        // competing correspondence; keep the candidate that passed depth testing.
        var ReceiverWeight = 1.0;
        if (HasSeparateHit && IncidentInside && HitInside) {
            ReceiverWeight = max(UseIncidentPoint ? 0.0 : StaticOverlap, HitIncidentOverlap);
            if (Motion.w > 0.0 && ReceiverWeight < 1.0) {
                let RasterHit = Reprojection.PrevCoord + Prev.f2Jitter * NdcToPixels;
                if (IsInsideScreen_f2(RasterHit, Prev.f4ViewportSize.xy)) {
                    let PlaneSupport = VirtualPlaneSupport(Position, SurfaceDepth, EffectiveHitDepth, RasterHit,
                                                          Reprojection.PrevCoord - PrevReflectionHit);
                    ReceiverWeight = max(ReceiverWeight, PlaneSupport);
                }
            }
        }
        Output.Radiance = lerp(Current, PrevRadiance,
                              g_SSR.Attribs.TemporalRadianceStabilityFactor * ReceiverWeight * SourceWeight);
        Output.Variance = lerp(CurrVarianceDepth.r, PrevVariance, g_SSR.Attribs.TemporalVarianceStabilityFactor);
    }
    else
    {
        Output.Radiance = Current;
        Output.Variance = 1.0f;
    }
    return Output;
}

// Dispatched over the tiles of the denoiser's list.
[shader("compute")]
[numthreads(SSR_TILE_SIZE, SSR_TILE_SIZE, 1)]
void ComputeTemporalAccumulationCS(uint3 WorkGroup : SV_GroupID,
                                 uint3 LocalId : SV_GroupThreadID,
                                 uint LocalIndex : SV_GroupIndex)
{
    let Tile = LoadListedTile(WorkGroup);
    let Size = int2(dimensions(g_OutputRadiance));
    if (Tile.Active) {
        // SSR_STATISTIC_PIXELS texels among the workgroup's 64 invocations.
        for (var Index = int(LocalIndex); Index < SSR_STATISTIC_PIXELS; Index += SSR_TILE_SIZE * SSR_TILE_SIZE)
        {
            let Cell = int2(Index % SSR_STATISTIC_SIDE, Index / SSR_STATISTIC_SIDE);
            g_CurrRadiance[Index] = g_TextureCurrRadiance.Load(int3(ClampScreenCoord(Tile.Origin + Cell - SSR_STATISTIC_RADIUS, Size), 0));
        }
    }
    GroupMemoryBarrierWithGroupSync();

    let Local = int2(LocalId.xy);
    let Pixel = Tile.Origin + Local;
    if ((Tile.Active || Tile.Retired) && all(Pixel < Size)) {
        // DFX-29, DFX-51: pixels outside the mask and the tiles beyond the
        // active ones, a retired tile's written here once, hold no history:
        // zero radiance, so no older reflection returns with the hits or is
        // read by the next frame's bilinear reprojection, and variance 1, as
        // where reprojection finds no history.
        var Output = Accumulation(float4(0.0), 1.0);
        if (Tile.Active && IsMaskedReflectionSample(HlslLoad(g_TextureMask, Pixel, 0))) {
            Output = Accumulate(Pixel, Local);
        }
        g_OutputRadiance.Store(Pixel, Output.Radiance);
        g_OutputVariance.Store(Pixel, float4(Output.Variance));
    }
}
