// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/PostProcess/ScreenSpaceReflection/private/SSR_ComputeSpatialReconstruction.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (../../LICENSE-diligentfx.txt).
// Modified: translated from HLSL via WGSL to Slang; see ../../PROVENANCE.md.
// DFX-25 places the reflection's virtual point as AMD's reflection denoiser
// does, ffx-reflection-dnsr/ffx_denoiser_reflections_reproject.h
// (https://github.com/GPUOpen-Effects/FidelityFX-Denoiser, revision
// d7dfecbabe7b9523b14e7b067216e06b86e8d189), MIT licensed
// (LICENSE-amd-fidelityfx-denoiser.txt).

#include "ScreenSpaceReflectionStructures.slang"
#include "BasicStructures.slang"
#include "PBR_Common.slang"
#include "SSR_Common.slang"
#ifndef SSR_OPTION_HALF_RESOLUTION
[[vk::constant_id(1)]] const bool SSR_OPTION_HALF_RESOLUTION = false;
#endif
#include "SSR_TileLists.slang"
#include "PostFX_Common.slang"

// cbuffer cbCameraAttribs
[[vk::binding(0, 0)]] ConstantBuffer<CameraAttribs> g_Camera;

// cbuffer cbScreenSpaceReflectionAttribs
[[vk::binding(1, 0)]] ConstantBuffer<ScreenSpaceReflectionAttribs> g_SSRAttribs;

struct Reconstruction
{
    float4 ResolvedRadiance;
    float2 VarianceAndSourceDisagreement;
    float ResolvedDepth;
};

// PROVENANCE.md DFX-62, DFX-72: the roughness and eligibility mask.
[[vk::binding(2, 0)]] Texture2D<float4> g_TextureMask;
[[vk::binding(3, 0)]] Texture2D<float4> g_TextureNormal;
[[vk::binding(4, 0)]] DepthTexture2D g_TextureDepth;
[[vk::binding(5, 0)]] Texture2D<float4> g_TextureRayDirectionPDF;
[[vk::binding(6, 0)]] Texture2D<float4> g_TextureIntersectSpecular;
// PROVENANCE.md DFX-29, DFX-73: the tiles the denoiser passes work on.
[[vk::binding(7, 0)]] StructuredBuffer<uint> g_TileList;
[[vk::binding(8, 0)]] Texture2D<float4> g_SourceMotionDisagreement;

[[vk::binding(9, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputResolvedRadiance;
// PROVENANCE.md DFX-72: the variance, the source's motion disagreement and
// the resolved depth in R, G and B, where upstream has a target for each.
// DFX-59: conventional device depths cluster near 1, where binary16 loses
// metres of precision.
#if SSR_OPTION_INVERTED_DEPTH
[[vk::binding(10, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputResolvedVarianceDepth;
#else
[[vk::binding(10, 0)]] [format("rgba32f")] WTexture2D<float4> g_OutputResolvedVarianceDepth;
#endif

struct PixelAreaStatistic
{
    float Mean;
    float Variance;
    float WeightSum;
    float4 ColorSum;
};

float3 LoadNormalWS(int2 PixelCoord)
{
    return HlslLoad(g_TextureNormal, PixelCoord, 0).xyz;
}

float LoadDepth(int2 PixelCoord)
{
    return HlslLoadDepth(g_TextureDepth, PixelCoord, 0);
}

float4 ComputeBlurKernelRotation(uint2 PixelCoord, uint FrameIndex)
{
    let Angle = Bayer4x4(PixelCoord, FrameIndex);
    return GetRotator(2.0 * M_PI * Angle);
}

// Loop-invariant GGX terms shared across all spatial reconstruction taps,
// matching PBR_Common's SmithGGXVisibilityCorrelated and NormalDistribution_GGX.
struct SpatialGgxTerms
{
    float AlphaSq;
    float OneMinusAlphaSq;
    float GgxVFactor;
    float NdfAlphaSq;
};

SpatialGgxTerms PrepareSpatialGgx(float Roughness, float NdotV)
{
    let Alpha = Roughness * Roughness;
    let AlphaSq = Alpha * Alpha;
    let OneMinusAlphaSq = 1.0 - AlphaSq;
    let GgxVFactor = sqrt(max(NdotV * NdotV * OneMinusAlphaSq + AlphaSq, 1e-7));
    let NdfAlpha = max(Alpha, 1e-3);
    let NdfAlphaSq = NdfAlpha * NdfAlpha;
    return SpatialGgxTerms(AlphaSq, OneMinusAlphaSq, GgxVFactor, NdfAlphaSq);
}

float2 ComputeWeightRayLengthPrepared(int2 PixelCoord, float3 V, float3 N, SpatialGgxTerms Ggx, float NdotV, float Weight)
{
    let RayDirectionPDF = HlslLoad(g_TextureRayDirectionPDF, PixelCoord, 0);
    let RayLenSq = dot(RayDirectionPDF.xyz, RayDirectionPDF.xyz);
    if (RayLenSq < 1e-12)
    {
        return float2(1e-6, 1e-6);
    }
    let InvRayLen = rsqrt(RayLenSq);
    let RayLength = RayLenSq * InvRayLen;
    let L = RayDirectionPDF.xyz * InvRayLen;
    let PDF = RayDirectionPDF.w;

    // PROVENANCE.md DFX-66: a ray straight along the view direction
    // (L == -V) has no half vector, and normalize(0) is NaN. pbrt-v4's
    // microfacet BxDFs reflect nothing there, so neither does this.
    let HalfSum = L + V;
    let HalfLenSq = dot(HalfSum, HalfSum);
    if (!(HalfLenSq > 0.0))
    {
        return float2(1e-6, RayLength);
    }
    let H = HalfSum * rsqrt(HalfLenSq);

    let NdotH = saturate(dot(N, H));
    let NdotL = saturate(dot(N, L));

    let GgxV = NdotL * Ggx.GgxVFactor;
    let GgxL = NdotV * sqrt(max(NdotL * NdotL * Ggx.OneMinusAlphaSq + Ggx.AlphaSq, 1e-7));
    let Vis = 0.5 / (GgxV + GgxL);
    let nh2 = NdotH * NdotH;
    let f = nh2 * Ggx.NdfAlphaSq + (1.0 - nh2);
    let D = Ggx.NdfAlphaSq / max(PI * f * f, 1e-9);
    let LocalBRDF = Vis * D * NdotL * Weight;
    return float2(max(LocalBRDF / max(PDF, 1e-5), 1e-6), RayLength);
}

float2 ComputeWeightRayLength(int2 PixelCoord, float3 V, float3 N, float Roughness, float NdotV, float Weight)
{
    return ComputeWeightRayLengthPrepared(PixelCoord, V, N, PrepareSpatialGgx(Roughness, NdotV), NdotV, Weight);
}

// Weighted moments over tone-mapped luminance Value in [0, 1): avoids the
// per-sample division of online Welford while remaining numerically exact.
void ComputeWeightedVariance(inout PixelAreaStatistic Stat, float4 SampleColor, float Weight)
{
    Stat.ColorSum += Weight * SampleColor;
    Stat.WeightSum += Weight;

    let Value = Luminance(SampleColor.rgb);
    let WeightedValue = Weight * Value;
    Stat.Mean += WeightedValue;
    Stat.Variance += WeightedValue * Value;
}

// PROVENANCE.md DFX-25: the depth of the reflection's virtual point, the hit
// distance beyond the surface along the view ray, as AMD's reflection denoiser
// places it (FFX_DNSR_Reflections_GetHitPositionReprojection). Upstream took
// the whole distance for the camera-space Z, which places the point too far by
// the inverse cosine of the ray's angle from the view axis.
float ComputeResolvedDepth(float3 PositionWS, float Depth, float SurfaceHitDistance)
{
    // With no secondary distance, the reflected point is the receiver itself.
    // Preserve its depth exactly for temporal transport by the receiver's motion.
    if (SurfaceHitDistance == 0.0) { return Depth; }
    let CameraSurfaceDistance = distance(g_Camera.f4Position.xyz, PositionWS);
    let SurfaceCameraZ = DepthToCameraZ(Depth, g_Camera.mProj);
    return CameraZToDepth(SurfaceCameraZ * (CameraSurfaceDistance + SurfaceHitDistance) / max(CameraSurfaceDistance, 1e-6), g_Camera.mProj);
}

float3 ScreenSpaceToWorldSpace(float3 ScreenCoordUV)
{
    return InvProjectPosition(ScreenCoordUV, g_Camera.mViewProjInv);
}

// The ray texel a tap `Offset` pixels from the pixel at `Position` reads.
int2 ReconstructionTapCoord(float2 Position, float2 Offset)
{
    if (SSR_OPTION_HALF_RESOLUTION) {
        // DFX-55: the block containing the displaced pixel centre. Upstream
        // adds half a ray texel after scaling, advancing odd pixels a block.
        return ClampScreenCoord(int2(floor(0.5 * (Position + Offset))), int2(dimensions(g_TextureIntersectSpecular)));
    }
    return ClampScreenCoord(int2(Position + Offset), int2(g_Camera.f4ViewportSize.xy));
}

// PROVENANCE.md DFX-70: each Poisson tap's spatial weight,
// ComputeSpatialWeight(z * z, SSR_SPATIAL_RECONSTRUCTION_SIGMA) of its distance z (the
// third component of Poisson below), exp(-z^2 / (2 * 0.9^2)), evaluated in double precision
// and rounded to float, in the order of the taps: constants, so no pixel evaluates them.
static const float SSR_SPATIAL_RECONSTRUCTION_WEIGHTS[SSR_SPATIAL_RECONSTRUCTION_SAMPLES] = {
    0.772831798, 0.570022464, 0.838854373, 0.769187391,
    0.758268833, 0.940613329, 0.613583684, 0.650469303,
};

static const float2 SSR_SPATIAL_RECONSTRUCTION_POISSON[SSR_SPATIAL_RECONSTRUCTION_SAMPLES] = {
    float2(-0.4706069, -0.4427112),
    float2(-0.9057375,  0.3003471),
    float2(-0.3487388,  0.4037880),
    float2( 0.1023042,  0.6439373),
    float2( 0.5699277,  0.3513750),
    float2( 0.2939128, -0.1131226),
    float2( 0.7836658, -0.4208784),
    float2( 0.1564120, -0.8198990),
};

// A frozen Bayer rotation still imprints its 4x4 period on HDR edges.
// Deterministic rays use the same disk everywhere. XY are offsets within
// the tile reach, Z is the Gaussian weight at radius 0, 0.5 or 0.85.
static const int DISK_SAMPLES = 9;
static const float3 DISK[DISK_SAMPLES] = {
    float3( 0.0,  0.0, 1.0),
    float3(-0.5,  0.0, 0.856996894),
    float3( 0.5,  0.0, 0.856996894),
    float3( 0.0, -0.5, 0.856996894),
    float3( 0.0,  0.5, 0.856996894),
    float3(-0.60104076, -0.60104076, 0.640191674),
    float3( 0.60104076, -0.60104076, 0.640191674),
    float3(-0.60104076,  0.60104076, 0.640191674),
    float3( 0.60104076,  0.60104076, 0.640191674),
};

// Compare receivers in the centre's tangent plane. A grazing floor can
// span many metres of camera Z while remaining on the same plane.
float ReceiverWeight(int2 SampleCoord, float3 PositionWS, float3 NormalWS, float PlaneScale)
{
    int2 SourcePixel;
    let Mask = SelectReflectionPixel(g_TextureMask, SampleCoord, SSR_OPTION_HALF_RESOLUTION,
                                     int2(g_Camera.f4ViewportSize.xy), SourcePixel);
    if (!IsMaskedReflectionSample(Mask)) { return 0.0; }
    let SampleDepth = LoadDepth(SourcePixel);
    if (IsBackground(SampleDepth, g_SSRAttribs.FarPlaneDepth)) { return 0.0; }

    let CosN = max(dot(NormalWS, LoadNormalWS(SourcePixel)), 0.0);
    let W2 = CosN * CosN;
    let W4 = W2 * W2;
    let W8 = W4 * W4;
    let W16 = W8 * W8;
    let WeightN = W16 * W16;
    let SampleUV = (float2(SourcePixel) + 0.5) * g_Camera.f4ViewportSize.zw;
    let SamplePositionWS = ScreenSpaceToWorldSpace(float3(SampleUV, SampleDepth));
    let PlaneDist = abs(dot(SamplePositionWS - PositionWS, NormalWS));
    return WeightN * exp(-PlaneDist / PlaneScale);
}

Reconstruction ReconstructCenter(float2 Position, float3 PositionWS, float Depth, float3 ViewWS,
                                 float3 NormalWS, SpatialGgxTerms Ggx, float NdotV, float PlaneScale)
{
    let CenterCoord = ReconstructionTapCoord(Position, float2(0.0));
    // Across a split quad the centre ray can belong to a different receiver.
    if (SSR_OPTION_HALF_RESOLUTION && ReceiverWeight(CenterCoord, PositionWS, NormalWS, PlaneScale) <= 1e-6) {
        return Reconstruction(float4(0.0), float2(0.0), Depth);
    }
    let Center = HlslLoad(g_TextureIntersectSpecular, CenterCoord, 0);
    var CenterDisagreement = 0.0;
    var CenterHitDistance = 0.0;
    if (Center.a > 0.0)
    {
        CenterDisagreement = saturate(g_SourceMotionDisagreement.Load(int3(CenterCoord, 0)).r);
        // The centre's spatial weight, at distance 0, is 1.
        let WeightLength = ComputeWeightRayLengthPrepared(CenterCoord, ViewWS, NormalWS, Ggx, NdotV, 1.0);
        if (WeightLength.x > 1.0e-6)
        {
            CenterHitDistance = WeightLength.y;
        }
    }
    return Reconstruction(min(Center, float4(HALF_MAX)), float2(0.0, CenterDisagreement), ComputeResolvedDepth(PositionWS, Depth, CenterHitDistance));
}

Reconstruction Reconstruct(int2 PixelCoord, float Roughness)
{
    let Position = float2(PixelCoord) + 0.5;
    let ScreenCoordUV = Position * g_Camera.f4ViewportSize.zw;
    let Depth = LoadDepth(PixelCoord);
    let PositionWS = ScreenSpaceToWorldSpace(float3(ScreenCoordUV, Depth));
    let NormalWS = LoadNormalWS(PixelCoord);
    let ViewWS = normalize(g_Camera.f4Position.xyz - PositionWS);
    // DFX-40: clamped above 0 as Filament (MIN_N_DOT_V) and Bevy clamp it: at 0 a mirror's
    // visibility term is 0.5 / 0 and the weight NaN.
    let NdotV = clamp(dot(NormalWS, ViewWS), 1e-4, 1.0);
    let Ggx = PrepareSpatialGgx(Roughness, NdotV);

    let SurfaceCameraZ = DepthToCameraZ(Depth, g_Camera.mProj);
    let PlaneScale = max(0.02 * abs(SurfaceCameraZ), 1e-4);

    // PROVENANCE.md DFX-66: a mirror's kernel radius is under 0.4 px (at
    // most SSR_SPATIAL_RECONSTRUCTION_MAX_RADIUS times saturate(5 * 0.01))
    // and its Poisson taps lie within 0.955 of its centre, so every tap
    // reads the pixel's own ray texel and their weighted mean is that
    // texel. Read it once.
    if (IsMirrorReflection(Roughness))
    {
        return ReconstructCenter(Position, PositionWS, Depth, ViewWS, NormalWS, Ggx, NdotV, PlaneScale);
    }
    // Scale the footprint by the reflected part of the optical path.
    // Keep the full search radius on misses and across split receiver quads.
    let CenterCoord = ReconstructionTapCoord(Position, float2(0.0));
    let CenterColor = HlslLoad(g_TextureIntersectSpecular, CenterCoord, 0);
    var ConeScale = 1.0;
    if (CenterColor.a > 0.0 && (!SSR_OPTION_HALF_RESOLUTION ||
        ReceiverWeight(CenterCoord, PositionWS, NormalWS, PlaneScale) > 1e-6))
    {
        let CenterRay = HlslLoad(g_TextureRayDirectionPDF, CenterCoord, 0);
        let CenterRayLenSq = dot(CenterRay.xyz, CenterRay.xyz);
        let CenterHitDistance = CenterRayLenSq > 1e-12 ? sqrt(CenterRayLenSq) : 0.0;
        let CameraSurfaceDistance = distance(g_Camera.f4Position.xyz, PositionWS);
        ConeScale = saturate(2.0 * CenterHitDistance / max(CenterHitDistance + CameraSurfaceDistance, 1e-5));
    }

    let RoughnessFactor = saturate(float(SSR_SPATIAL_RECONSTRUCTION_ROUGHNESS_FACTOR) * Roughness);
    let Radius = lerp(0.0, min(g_SSRAttribs.SpatialReconstructionRadius, float(SSR_SPATIAL_RECONSTRUCTION_MAX_RADIUS)), RoughnessFactor) * ConeScale;
    let Deterministic = g_SSRAttribs.GGXImportanceSampleBias >= 1.0;
    let SampleCount = Deterministic ? DISK_SAMPLES : SSR_SPATIAL_RECONSTRUCTION_SAMPLES;
    var Rotator = float4(0.0);
    if (!Deterministic) {
        Rotator = ComputeBlurKernelRotation(uint2(PixelCoord), g_Camera.uiFrameIndex);
    }

    PixelAreaStatistic PixelAreaStat = {};
    PixelAreaStat.ColorSum = float4(0.0, 0.0, 0.0, 0.0);
    PixelAreaStat.WeightSum = 0.0;
    PixelAreaStat.Variance = 0.0;
    PixelAreaStat.Mean = 0.0;

    var NearestSurfaceHitDistance = 0.0;
    var SourceDisagreement = 0.0;

    for (var SampleIdx = 0; SampleIdx < SampleCount; SampleIdx++)
    {
        float3 Tap;
        if (Deterministic) {
            Tap = DISK[SampleIdx];
        } else {
            let Xi = RotateVector(Rotator, SSR_SPATIAL_RECONSTRUCTION_POISSON[SampleIdx]);
            Tap = float3(Xi, SSR_SPATIAL_RECONSTRUCTION_WEIGHTS[SampleIdx]);
        }
        let SampleCoord = ReconstructionTapCoord(Position, Radius * Tap.xy);
        let SurfaceWeight = ReceiverWeight(SampleCoord, PositionWS, NormalWS, PlaneScale);
        if (SurfaceWeight <= 1e-6) { continue; }
        let WeightS = Tap.z * SurfaceWeight;
        let WeightLength = ComputeWeightRayLengthPrepared(SampleCoord, ViewWS, NormalWS, Ggx, NdotV, WeightS);
        var SampleColor = HlslLoad(g_TextureIntersectSpecular, SampleCoord, 0);
        // DFX-16: tone-map before averaging so a single bright hit cannot dominate;
        // confidence shares the weight (DFX-17).
        SampleColor = SampleColor / (1.0 + Luminance(SampleColor.rgb));
        ComputeWeightedVariance(PixelAreaStat, SampleColor, WeightLength.x);
        if (SampleColor.a > 0.0) {
            let Disagreement = g_SourceMotionDisagreement.Load(int3(SampleCoord, 0)).r;
            SourceDisagreement += WeightLength.x * SampleColor.a * Disagreement;
        }

        // DFX-56: misses retain their endpoint length, including HALF_MAX
        // beyond the far plane. Only a confirmed hit supplies the virtual
        // point distance; an all-miss kernel keeps 0 and the surface depth.
        if (SampleColor.a > 0.0 && WeightLength.x > 1.0e-6) {
            NearestSurfaceHitDistance = max(WeightLength.y, NearestSurfaceHitDistance);
        }
    }

    // A thin glossy strip can lie between every Poisson tap.
    if (PixelAreaStat.WeightSum <= 1e-6) {
        return ReconstructCenter(Position, PositionWS, Depth, ViewWS, NormalWS, Ggx, NdotV, PlaneScale);
    }

    Reconstruction Output = {};
    let InvWeightSum = 1.0 / PixelAreaStat.WeightSum;
    Output.ResolvedRadiance = PixelAreaStat.ColorSum * InvWeightSum;
    // DFX-16: undo the tone mapping. DFX-46: at most HALF_MAX, which rounding
    // past it near luminance 1 would carry to +infinity in the RGBA16F target.
    Output.ResolvedRadiance = min(Output.ResolvedRadiance / (1.0 - Luminance(Output.ResolvedRadiance.rgb)), float4(float3(HALF_MAX), 1.0));
    // The contributors are the same BRDF-, luminance- and confidence-weighted
    // taps as optical reconstruction. A black hit is measured; a miss adds no weight.
    var RelativeDisagreement = 0.0;
    if (PixelAreaStat.ColorSum.a > 0.0) {
        RelativeDisagreement = saturate(SourceDisagreement / PixelAreaStat.ColorSum.a);
    }
    let MeanLum = PixelAreaStat.Mean * InvWeightSum;
    let Variance = max(PixelAreaStat.Variance * InvWeightSum - MeanLum * MeanLum, 0.0);
    Output.VarianceAndSourceDisagreement = float2(Variance, RelativeDisagreement);
    Output.ResolvedDepth = ComputeResolvedDepth(PositionWS, Depth, NearestSurfaceHitDistance);
    return Output;
}

// Dispatched over the tiles of the denoiser's list.
[shader("compute")]
[numthreads(SSR_TILE_SIZE, SSR_TILE_SIZE, 1)]
void ComputeSpatialReconstructionCS(uint3 WorkGroup : SV_GroupID,
                                  uint3 Local : SV_GroupThreadID)
{
    let Tile = LoadListedTile(WorkGroup);
    let PixelCoord = Tile.Origin + int2(Local.xy);
    if (!(Tile.Active || Tile.Retired) || any(PixelCoord >= int2(dimensions(g_OutputResolvedRadiance)))) {
        return;
    }
    // DFX-23: temporal neighbourhood statistics read pixels the mask leaves
    // out and the tiles beyond the active ones, so both hold zero, a retired
    // tile's written here once.
    var Output = Reconstruction(float4(0.0), float2(0.0), 0.0);
    if (Tile.Active) {
        let Mask = HlslLoad(g_TextureMask, PixelCoord, 0);
        if (IsMaskedReflectionSample(Mask)) {
            Output = Reconstruct(PixelCoord, Mask.r);
        }
    }
#if SSR_OPTION_INVERTED_DEPTH
    // Rounded here rather than by the store, so the temporal pass can round
    // a surface's depth alike and compare the two (preserving binary16
    // subnormals across Vulkan/Metal/DX12).
    Output.ResolvedDepth = RoundToBinary16(Output.ResolvedDepth);
#endif
    g_OutputResolvedRadiance.Store(PixelCoord, Output.ResolvedRadiance);
    g_OutputResolvedVarianceDepth.Store(PixelCoord, float4(Output.VarianceAndSourceDisagreement, Output.ResolvedDepth, 0.0));
}
