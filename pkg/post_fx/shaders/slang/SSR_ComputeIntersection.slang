// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/PostProcess/ScreenSpaceReflection/private/SSR_ComputeIntersection.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.
// DFX-18 adds the depth-tolerance pass-through of Godot Engine's
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection.glsl
// (https://github.com/godotengine/godot, revision
// d851ae838de54a0bd3dde9043912f39c74265cdd), MIT licensed (LICENSE-godot.txt).
// DFX-20 traces the mirror direction at full importance-sample bias, as that
// file does (revision ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable).
// DFX-54 counts each mip's cells as that file's compute_cell_count does
// (revision d851ae838de54a0bd3dde9043912f39c74265cdd).

#include "ScreenSpaceReflectionStructures.slang"
#include "BasicStructures.slang"
#include "PBR_Common.slang"
#include "SSR_Common.slang"
#include "SSR_TileLists.slang"

#include "SSR_Reprojection.slang"

struct TracedRay
{
    float4 Specular;
    float4 DirectionPDF;
    float SourceMotionDisagreement;
};

[[vk::binding(2, 0)]] Texture2D<float4> g_TextureRadiance;
[[vk::binding(3, 0)]] Texture2D<float4> g_TextureNormal;
// PROVENANCE.md DFX-62, DFX-72: the full-resolution roughness and eligibility mask, which chooses
// the pixels traced and, at half resolution, each block's.
[[vk::binding(4, 0)]] Texture2D<float4> g_TextureMask;
[[vk::binding(5, 0)]] Texture2D<float4> g_TextureMotion;

[[vk::binding(6, 0)]] Texture2D<float4> g_TextureBlueNoise;
[[vk::binding(7, 0)]] Texture2D<float4> g_TextureDepthHierarchy;
// PROVENANCE.md DFX-65: the caller's previous depth buffer, a depth texture.
[[vk::binding(9, 0)]] DepthTexture2D g_TexturePreviousDepth;
// PROVENANCE.md DFX-73: the tiles of rays that hold a pixel to trace.
[[vk::binding(8, 0)]] StructuredBuffer<uint> g_TileList;

[[vk::binding(10, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputRadiance;
[[vk::binding(11, 0)]] [format("rgba16f")] WTexture2D<float4> g_OutputRayDirectionPDF;
#if SSR_OPTION_COMPACT_FORMATS
[[vk::binding(12, 0)]] [format("r8")] WTexture2D<float4> g_OutputSourceMotionDisagreement;
#else
[[vk::binding(12, 0)]] [format("r32f")] WTexture2D<float4> g_OutputSourceMotionDisagreement;
#endif
// Mip 0 of the depth hierarchy is the scene depth buffer itself, saving a
// full-resolution R32F copy every frame.
[[vk::binding(13, 0)]] DepthTexture2D g_TextureDepth;
// DFX-29, DFX-73: per denoiser tile, whether any ray in the tile found a
// confident hit (recorded here directly with zero workgroup barriers,
// eliminating ClassifyDenoiserTilesCS).
[[vk::binding(14, 0)]] RWStructuredBuffer<Atomic<uint>> g_TileHits;

// PROVENANCE.md DFX-54: a mip's cells are its texels, max(1, size >> mip) a side, as Godot's
// compute_cell_count counts them, not size / 2^mip, which addresses past the last texel.
// DFX-70: that size and its reciprocal, as the host computed them for the hierarchy.
float4 GetMipResolution(int MipLevel)
{
    return g_SSR.DepthHierarchyMips[MipLevel];
}

float2 LoadRandomVector2D(int2 PixelCoord)
{
    return HlslLoad(g_TextureBlueNoise, PixelCoord & int2(127), 0).xy;
}

// The roughness (R) and eligibility (G) of a pixel.
float4 LoadMask(int2 PixelCoord)
{
    return HlslLoad(g_TextureMask, PixelCoord, 0);
}

float3 LoadNormalWS(int2 PixelCoord)
{
    return HlslLoad(g_TextureNormal, PixelCoord, 0).xyz;
}

float LoadDepthHierarchy(int2 PixelCoord, int MipLevel)
{
    if (MipLevel == 0) {
        return HlslLoadDepth(g_TextureDepth, PixelCoord, 0);
    }
    return HlslLoad(g_TextureDepthHierarchy, PixelCoord, MipLevel - 1).x;
}

#if SSR_OPTION_PREVIOUS_FRAME
float2 LoadMotion(int2 PixelCoord)
{
    return NdcMotion(HlslLoad(g_TextureMotion, PixelCoord, 0)).xy * F3NDC_XYZ_TO_UVD_SCALE.xy;
}
#endif

// PROVENANCE.md DFX-46: +infinity reads as HALF_MAX, so spatial
// reconstruction's tone map (DFX-16) makes no inf / inf.
float3 LoadRadiance(int2 PixelCoord)
{
    return clamp(HlslLoad(g_TextureRadiance, PixelCoord, 0).xyz, float3(0.0), float3(HALF_MAX));
}

void InitialAdvanceRay(float3 Origin,
                     float3 Direction,
                     float3 InvDirection,
                     float3 NegOriginInvDir,
                     float2 CurrentMipResolution,
                     float2 InvCurrentMipResolution,
                     float2 FloorOffset,
                     float2 UVOffset,
                     inout float3 Position,
                     inout float CurrentT)
{
    let CurrentMipPosition = CurrentMipResolution * Origin.xy;

    // Intersect ray with the half box that is pointing away from the ray origin.
    var XYPlane = floor(CurrentMipPosition) + FloorOffset;
    XYPlane = XYPlane * InvCurrentMipResolution + UVOffset;

    // o + d * t = p' => t = (p' - o) / d
    let T = XYPlane * InvDirection.xy + NegOriginInvDir.xy;
    CurrentT = min(T.x, T.y);
    Position = Origin + CurrentT * Direction;
}

bool AdvanceRay(float3 Origin,
              float3 Direction,
              float3 InvDirection,
              float3 NegOriginInvDir,
              float2 CurrentMipPosition,
              float2 InvCurrentMipResolution,
              float2 FloorOffset,
              float2 UVOffset,
              float SurfaceDepth,
              inout float3 Position,
              inout float CurrentT)
{
    // Create boundary planes
    var XYPlane = floor(CurrentMipPosition) + FloorOffset;
    XYPlane = XYPlane * InvCurrentMipResolution + UVOffset;
    let BoundaryPlanes = float3(XYPlane, SurfaceDepth);

    // Intersect ray with the half box that is pointing away from the ray origin.
    // o + d * t = p' => t = (p' - o) / d
    var T = BoundaryPlanes * InvDirection + NegOriginInvDir;

    // Prevent using z plane when shooting out of the depth buffer.
#if SSR_OPTION_INVERTED_DEPTH
    T.z = (Direction.z < 0.0 ? T.z : FLT_MAX);
#else
    T.z = (Direction.z > 0.0 ? T.z : FLT_MAX);
#endif

    // Choose nearest intersection with a boundary.
    let TMin = min(min(T.x, T.y), T.z);

#if SSR_OPTION_INVERTED_DEPTH
    // Larger z means closer to the camera.
    let AboveSurface = SurfaceDepth < Position.z;
#else
    // Smaller z means closer to the camera.
    let AboveSurface = SurfaceDepth > Position.z;
#endif

    // Decide whether we are able to advance the ray until we hit the xy boundaries or if we had to clamp it at the surface.
    // We use the asuint comparison to avoid NaN / Inf logic, also we actually care about bitwise equality here to see if t_min is the t.z we fed into the min3 above.
    let SkippedTile = asuint(TMin) != asuint(T.z) && AboveSurface;

    // Make sure to only advance the ray if we're still above the surface.
    CurrentT = (AboveSurface ? TMin : CurrentT);

    // Advance ray
    Position = Origin + CurrentT * Direction;

    return SkippedTile;
}

// DFX-18: whether a ray at the most detailed mip is behind the depth surface by at least the depth
// buffer thickness, the distance at which ValidateHit's confidence reaches zero.
// DFX-72: both points lie on the view ray through the screen position, so their distance is that of
// their camera Z times the ray's length at camera Z 1 (ScreenXYDepthToViewSpace's X and Y there).
bool IsBehindSurfaceThickness(float3 Position, float SurfaceDepth)
{
#if SSR_OPTION_INVERTED_DEPTH
    let BelowSurface = Position.z < SurfaceDepth;
#else
    let BelowSurface = Position.z > SurfaceDepth;
#endif
    if (!BelowSurface || IsCurrentBackground(SurfaceDepth)) {
        return false;
    }
    let Proj = cbCameraAttribs.g_CurrCamera.mProj;
    let SurfaceZ = DepthToCameraZ(SurfaceDepth, Proj);
    let RayZ = DepthToCameraZ(Position.z, Proj);
    let NDC = TexUVToNormalizedDeviceXY(Position.xy);
    let ViewRay = float3((NDC.x - Proj[2][0]) / Proj[0][0], (NDC.y - Proj[2][1]) / Proj[1][1], 1.0);
    let Delta = RayZ - SurfaceZ;
    let Threshold = g_SSR.Attribs.DepthBufferThickness * (SurfaceZ + FLT_EPS);
    return Delta * Delta * dot(ViewRay, ViewRay) >= Threshold * Threshold;
}

// PROVENANCE.md DFX-69: whether a non-background depth cell faces away from the ray
// (dot(HitNormalWS, RayDirectionWS) > 0), which ValidateHit rejects. Passing through at the most
// detailed mip lets reflection rays over stepped geometry (e.g. horizontal voxel top faces)
// continue to the front-facing vertical step behind them instead of falling back to the sky.
bool IsBackFacingSurface(float SurfaceDepth, int2 TexelCoords, float3 RayDirectionWS)
{
    if (IsCurrentBackground(SurfaceDepth)) {
        return false;
    }
    return dot(LoadNormalWS(TexelCoords), RayDirectionWS) > 0.0;
}

// Requires origin and direction of the ray to be in screen space [0, 1] x [0, 1]
float3 HierarchicalRaymarch(float3 Origin, float3 Direction, float3 RayDirectionWS, float2 ScreenSize, int MostDetailedMip, uint MaxTraversalIntersections, inout bool ValidHit)
{
    let InvDirection = float3(
                    (Direction.x != 0.0 ? 1.0 / Direction.x : FLT_MAX),
                    (Direction.y != 0.0 ? 1.0 / Direction.y : FLT_MAX),
                    (Direction.z != 0.0 ? 1.0 / Direction.z : FLT_MAX));
    let NegOriginInvDir = -Origin * InvDirection;

    // Start on mip with highest detail.
    var CurrentMip = MostDetailedMip;

    let MostDetailedMipResolution = GetMipResolution(MostDetailedMip);

    // Offset to the bounding boxes uv space to intersect the ray with the center of the next pixel.
    // This means we ever so slightly over shoot into the next region.
    var UVOffset = 0.005 * float(1u << uint(MostDetailedMip)) / ScreenSize;
    UVOffset.x = (Direction.x < 0.0f ? -UVOffset.x : UVOffset.x);
    UVOffset.y = (Direction.y < 0.0f ? -UVOffset.y : UVOffset.y);

    // Offset applied depending on current mip resolution to move the boundary to the left/right upper/lower border depending on ray direction.
    float2 FloorOffset = {};
    FloorOffset.x = (Direction.x < 0.0f ? 0.0f : 1.0f);
    FloorOffset.y = (Direction.y < 0.0f ? 0.0f : 1.0f);

    // Initially advance ray to avoid immediate self intersections.
    float CurrentT = {};
    float3 Position = {};
    InitialAdvanceRay(Origin, Direction, InvDirection, NegOriginInvDir, MostDetailedMipResolution.xy, MostDetailedMipResolution.zw, FloorOffset, UVOffset, Position, CurrentT);

    // DFX-52: the hierarchy's top mip, SSR_DEPTH_HIERARCHY_MAX_MIP (screen_space_reflection.rs)
    // or lower where the screen's longer side is under 64 pixels.
    let TopMip = int(g_SSR.DepthHierarchyTopMip);

    // DFX-30: at most SSR_MAX_TRAVERSAL_INTERSECTIONS lookups.
    let MostIntersections = min(MaxTraversalIntersections, uint(SSR_MAX_TRAVERSAL_INTERSECTIONS));
    var Idx = 0u;
    while (Idx < MostIntersections && CurrentMip >= MostDetailedMip)
    {
        // DFX-22: stop at the viewport boundary before loading another tile.
        if (any(Position.xy < float2(0.0)) || any(Position.xy >= float2(1.0))) {
            break;
        }
        // DFX-26: stop at the far plane, where a ray can only miss, as AMD's
        // hybrid traversal does, instead of descending every mip there.
        // DFX-61: here a ray that a cell-boundary step carried to or past it.
        if (IsCurrentBackground(Position.z)) {
            break;
        }
        // DFX-54: as Godot does, per lookup; nearly every lookup changes the mip. DFX-70: read,
        // not measured or divided.
        let CurrentMipSize = GetMipResolution(CurrentMip);
        let CurrentMipResolution = CurrentMipSize.xy;
        let InvCurrentMipResolution = CurrentMipSize.zw;
        let CurrentMipPosition = CurrentMipResolution * Position.xy;
        let SurfaceDepth = LoadDepthHierarchy(int2(CurrentMipPosition), CurrentMip);

        // DFX-18: as Godot's hierarchical SSR does, a ray behind the surface by more than the
        // thickness passes through to the next cell at the same mip instead of ending there.
        if (CurrentMip == MostDetailedMip && IsBehindSurfaceThickness(Position, SurfaceDepth))
        {
            var XYPlane = floor(CurrentMipPosition) + FloorOffset;
            XYPlane = XYPlane * InvCurrentMipResolution + UVOffset;
            let T = XYPlane * InvDirection.xy + NegOriginInvDir.xy;
            CurrentT = min(T.x, T.y);
            Position = Origin + CurrentT * Direction;
            Idx += 1u;
            continue;
        }

        let SkippedTile = AdvanceRay(Origin, Direction, InvDirection, NegOriginInvDir, CurrentMipPosition, InvCurrentMipResolution, FloorOffset, UVOffset, SurfaceDepth, Position, CurrentT);

        // DFX-61: a cell that holds only background is the far plane; a ray stopped at it rather
        // than at the cell's edge reached the plane (DFX-26). Its depth there is the far plane's
        // up to rounding, which DFX-48 must read as background.
        if (!SkippedTile && IsCurrentBackground(SurfaceDepth)) {
            Position.z = DepthFarPlane;
            break;
        }

        // If the ray would terminate at the most detailed mip on a back-facing surface that
        // ValidateHit rejects (whether entering from in front or behind), step past this cell
        // instead of ending on a guaranteed miss.
        if (!SkippedTile && CurrentMip == MostDetailedMip && IsBackFacingSurface(SurfaceDepth, int2(ScreenSize * Position.xy), RayDirectionWS))
        {
            var XYPlane = floor(CurrentMipPosition) + FloorOffset;
            XYPlane = XYPlane * InvCurrentMipResolution + UVOffset;
            let T = XYPlane * InvDirection.xy + NegOriginInvDir.xy;
            CurrentT = min(T.x, T.y);
            Position = Origin + CurrentT * Direction;
            Idx += 1u;
            continue;
        }

        // Don't increase mip further than this because we did not generate it
        let NextMipIsOutOfRange = SkippedTile && (CurrentMip >= TopMip);
        if (!NextMipIsOutOfRange)
        {
            CurrentMip += (SkippedTile ? 1 : -1);
        }

        Idx += 1u;
    }

    // DFX-38: only a ray that descended below the most detailed mip hit; one that ran out of
    // lookups reports a miss (AR-12), as do the early exits above.
    ValidHit = CurrentMip < MostDetailedMip;

    return Position;
}

float CalculateEdgeVignette(float2 Hit, float2 ScreenSize)
{
    let FOV = 0.05 * float2(ScreenSize.y / ScreenSize.x, 1.0);
    let Border = smoothstep(float2(0.0f, 0.0f), FOV, Hit.xy) * (1.0 - smoothstep(float2(1.0f, 1.0f) - FOV, float2(1.0f, 1.0f), Hit.xy));
    return Border.x * Border.y;
}

// DFX-70: `SurfaceDepth` receives the most detailed depth at the hit's texel, which a hit of
// non-zero confidence has loaded, for SourceHistoryWeight.
#if SSR_OPTION_PREVIOUS_FRAME
float ValidateHit(float3 Hit, float2 HitPrev, float2 ScreenCoordUV, float3 ReceiverNormalWS, float3 RayDirectionWS, float2 ScreenSize, float DepthBufferThickness, inout float SurfaceDepthOut)
#else
float ValidateHit(float3 Hit, float2 ScreenCoordUV, float3 ReceiverNormalWS, float3 RayDirectionWS, float2 ScreenSize, float DepthBufferThickness, inout float SurfaceDepthOut)
#endif
{
    // Reject hits outside the view frustum
    if (Hit.x < 0.0f || Hit.y < 0.0f || Hit.x > 1.0f || Hit.y > 1.0f) {
        return 0.0;
    }

    // Never self-reflect the origin texel itself.
    let OriginTexel = int2(ScreenSize * ScreenCoordUV);
    let TexelCoords = int2(ScreenSize * Hit.xy);
    if (all(TexelCoords == OriginTexel)) {
        return 0.0;
    }

    // Don't lookup radiance from the background.
    let SurfaceDepth = HlslLoadDepth(g_TextureDepth, TexelCoords, 0);
    SurfaceDepthOut = SurfaceDepth;

    if (IsCurrentBackground(SurfaceDepth)) {
        return 0.0;
    }

    // We check if we hit the surface from the back, these should be rejected.
    let HitNormalWS = LoadNormalWS(TexelCoords);
    if (dot(HitNormalWS, RayDirectionWS) > 0.0) {
        return 0.0;
    }

    // PROVENANCE.md DFX-69: reject near-origin hits only on the same plane to avoid immediate
    // self-reflection, while keeping genuine contact reflections against adjacent angled surfaces
    // (such as a vertical or sloped shore wall meeting horizontal water).
    let ManhattanDist = abs(Hit.xy - ScreenCoordUV);
    if (ManhattanDist.x < (2.0f / ScreenSize.x) && ManhattanDist.y < (2.0f / ScreenSize.y)
        && dot(HitNormalWS, ReceiverNormalWS) > 0.9) {
        return 0.0;
    }

    let SurfaceVS = ScreenXYDepthToViewSpace(float3(Hit.xy, SurfaceDepth), cbCameraAttribs.g_CurrCamera.mProj);
    let HitVS = ScreenXYDepthToViewSpace(Hit, cbCameraAttribs.g_CurrCamera.mProj);
    let Distance = distance(SurfaceVS, HitVS);

    // Fade out hits near the screen borders
#if SSR_OPTION_PREVIOUS_FRAME
    let Vignette = min(CalculateEdgeVignette(HitPrev.xy, ScreenSize), CalculateEdgeVignette(Hit.xy, ScreenSize));
#else
    let Vignette = CalculateEdgeVignette(Hit.xy, ScreenSize);
#endif

    // We accept all hits that are within a reasonable minimum screen-space distance below the surface.
    // Add constant in linear space to avoid growing of the reflections towards the reflected objects.
    var Confidence = 1.0f - smoothstep(0.0f, DepthBufferThickness, Distance * (1.0 / (SurfaceVS.z + FLT_EPS)));
    Confidence *= Confidence;

    return Vignette * Confidence;
}

float3 SmithGGXSampleVisibleNormalHemisphere(float3 View, float Alpha, float2 Xi)
{
    return SmithGGXSampleVisibleNormalSC(View, Alpha, Alpha, Xi.x, Xi.y);
}

float4 SampleReflectionVector(float3 View, float3 Normal, float Roughness, int2 PixelCoord)
{
    let AlphaRoughness = Roughness * Roughness;
    // DFX-20, DFX-40: at full bias or delta roughness, MicroNormalTS is (0, 0, 1),
    // so the reflected ray is reflect(-View, Normal) directly without loading blue
    // noise or constructing a tangent basis.
    if (g_SSR.Attribs.GGXImportanceSampleBias >= 1.0 || AlphaRoughness <= 0.0) {
        let NdotV = dot(View, Normal);
        let D = NormalDistribution_GGX(1.0, AlphaRoughness);
        let G1 = SmithGGXMasking(NdotV, AlphaRoughness);
        let PDF = G1 * D / (4.0 * NdotV + FLT_EPS);
        return float4(reflect(-View, Normal), PDF);
    }

    let N = Normal;
    let T = normalize(cross(N, (abs(N.y) > 0.5 ? float3(1.0, 0.0, 0.0) : float3(0.0, 1.0, 0.0))));
    let B = cross(T, N);
    let TangentToWorld = MatrixFromRows_f3(T, B, N);

    var Xi = LoadRandomVector2D(PixelCoord);
    // DFX-40: the noise is generated below 1 ((255 + 0.5) / 256), but its unorm storage rounds that
    // to 1, where the sampler's cap shrinks to a point opposite the view and can sum to zero.
    Xi.y = lerp(min(Xi.y, 255.5 / 256.0), 0.0, g_SSR.Attribs.GGXImportanceSampleBias);

    let ViewDirTS = mul(TangentToWorld, View);
    let MicroNormalTS = SmithGGXSampleVisibleNormalHemisphere(ViewDirTS, AlphaRoughness, Xi);
    let SampleDirTS = reflect(-ViewDirTS, MicroNormalTS);

    // Normal sampled with PDF: Dv(Ne) / (4 * dot(Ve, Ne))
    // Dv(Ne) = G1(Ve) * max(0, dot(Ve, Ne)) * D(Ne) / Ve.z
    let NdotV = ViewDirTS.z;
    let NdotH = MicroNormalTS.z;

    let D = NormalDistribution_GGX(NdotH, AlphaRoughness);
    let G1 = SmithGGXMasking(NdotV, AlphaRoughness);
    let PDF = G1 * D / (4.0 * NdotV + FLT_EPS);
    return float4(mul(SampleDirTS, TangentToWorld), PDF);
}

// The zero radiance and ray the pass writes where it does not trace.
TracedRay Miss()
{
    return TracedRay(float4(0.0), float4(0.0), 0.0);
}

#if SSR_OPTION_HALF_RESOLUTION
float2 HalfResolutionPosition(float2 Block, uint SampleIdx)
{
    // DFX-45: a one-pixel side traces its pixel inside the frame.
    return min(2.0 * floor(Block) + float2(float(SampleIdx & 1u), float(SampleIdx >> 1u)) + 0.5, cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy - 0.5);
}

float2 SelectReflectiveHalfResolutionPixel(float2 Block)
{
    let Preferred = ComputeHalfResolutionOffset(uint2(Block));
    // DFX-58: at most the quad's four pixels are considered, once each.
    static const uint SSR_HALF_RESOLUTION_QUAD_PIXELS = 4u;
    for (var Offset = 0u; Offset < SSR_HALF_RESOLUTION_QUAD_PIXELS; Offset++) {
        let Position = HalfResolutionPosition(Block, (Preferred + Offset) & 3u);
        let Pixel = int2(Position);
        if (IsMaskedReflectionSample(LoadMask(Pixel))) {
            return Position;
        }
    }
    // A listed tile holds quads without an eligible pixel, for which the
    // intersection reports a miss.
    return HalfResolutionPosition(Block, Preferred);
}
#endif

// The tracer knows the exact source texel, including on a coarse receiver grid.
// Validate its previous visibility independently of the reflector's depth.
// `SourceDepth` is the texel's most detailed depth, which ValidateHit loaded (DFX-70),
// and `MotionRaw` is the source pixel's already-loaded motion vector.
float SourceHistoryWeight(int2 Pixel, float SourceDepth, float4 MotionRaw, float3 ReceiverWS, float3 Normal)
{
    let Curr = cbCameraAttribs.g_CurrCamera;
    let Prev = cbCameraAttribs.g_PrevCamera;
    let Center = float2(Pixel) + 0.5;
    let Motion = NdcMotion(MotionRaw);
    let OldPixel = PreviousMotionPixel(Center, Motion.xy);
    if (!IsInsideScreen_f2(OldPixel, Prev.f4ViewportSize.xy)) { return 0.0; }
    let SourceWS = InvProjectPosition(float3(Center * Curr.f4ViewportSize.zw, SourceDepth), Curr.mViewProjInv);
    // W certifies depth motion only. Retain measured XY and fall back to the
    // camera-only previous Z when the source supplies no valid depth motion.
    let ExpectedZ = (Motion.w > 0.0 ? DepthToCameraZ(SourceDepth, Curr.mProj) + Motion.z : (mul(float4(SourceWS, 1.0), Prev.mView)).z);
    if (!(Prev.mProj[2][3] * ExpectedZ + Prev.mProj[3][3] > 0.0)) { return 0.0; }
    if (!PreviousSourceDepthAgrees(g_TexturePreviousDepth, OldPixel, ExpectedZ)) { return 0.0; }

    let OldSourceWS = InvProjectPosition(float3(OldPixel * Prev.f4ViewportSize.zw, CameraZToDepth(ExpectedZ, Prev.mProj)), Prev.mViewProjInv);
    let ImageWS = ReceiverWS + reflect(SourceWS - ReceiverWS, Normal);
    return VirtualImageOverlap(ImageWS, reflect(OldSourceWS - SourceWS, Normal), float2(0.0));
}

// Traces the ray of texel `Ray` of the ray textures.
TracedRay TraceRay(int2 Ray)
{
#if SSR_OPTION_HALF_RESOLUTION
    let Position = SelectReflectiveHalfResolutionPixel(float2(Ray) + 0.5);
#else
    let Position = float2(Ray) + 0.5;
#endif
    let Mask = LoadMask(int2(Position));
    if (!IsMaskedReflectionSample(Mask)) {
        return Miss();
    }

    let ScreenCoordUV = Position * cbCameraAttribs.g_CurrCamera.f4ViewportSize.zw;
    let NormalWS = LoadNormalWS(int2(Position));
    // PROVENANCE.md DFX-52: a normal that is not unit length, outside the input contract, has
    // no tangent frame to sample a reflection from (a zero normal's is NaN); it reports a miss.
    if (!(abs(dot(NormalWS, NormalWS) - 1.0) <= SSR_NORMAL_LENGTH_SQ_TOLERANCE)) {
        return Miss();
    }
    let NormalVS = (mul(float4(NormalWS, 0.0), cbCameraAttribs.g_CurrCamera.mView)).xyz;
    let Roughness = Mask.r;

    let IsMirror = IsMirrorReflection(Roughness);
    let MostDetailedMip = (IsMirror ? 0 : int(g_SSR.Attribs.MostDetailedMip));
    let MipResolution = GetMipResolution(MostDetailedMip).xy;

    let RayOriginSS = float3(ScreenCoordUV, LoadDepthHierarchy(int2(ScreenCoordUV * MipResolution), MostDetailedMip));
    let RayOriginVS = ScreenXYDepthToViewSpace(RayOriginSS, cbCameraAttribs.g_CurrCamera.mProj);

    let RayDirectionVS = SampleReflectionVector(-normalize(RayOriginVS), NormalVS, Roughness, Ray);
    let RayDirectionSS = ProjectDirection(RayOriginVS, RayDirectionVS.xyz, RayOriginSS, cbCameraAttribs.g_CurrCamera.mProj, cbCameraAttribs.g_CurrCamera.fNearPlaneZ);
    let RayDirectionWS = (mul(float4(RayDirectionVS.xyz, 0.0), cbCameraAttribs.g_CurrCamera.mViewInv)).xyz;

    var ValidHit = false;
    let SurfaceHitSS = HierarchicalRaymarch(RayOriginSS, RayDirectionSS, RayDirectionWS, cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy, MostDetailedMip, g_SSR.Attribs.MaxTraversalIntersections, ValidHit);
    let SurfaceHitVS = ScreenXYDepthToViewSpace(SurfaceHitSS, cbCameraAttribs.g_CurrCamera.mProj);

    var SourceDepth = 0.0;
    var Confidence = 0.0;
    var ReflectionRadiance = float3(0.0, 0.0, 0.0);
    var SourcePixel = int2(0);
    var SourceMotionRaw = float4(0.0);
    if (ValidHit) {
        SourcePixel = int2(cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy * SurfaceHitSS.xy);
#if SSR_OPTION_PREVIOUS_FRAME
        SourceMotionRaw = HlslLoad(g_TextureMotion, SourcePixel, 0);
        let Motion = NdcMotion(SourceMotionRaw).xy * F3NDC_XYZ_TO_UVD_SCALE.xy;
        let SurfaceHitSSPrev = SurfaceHitSS.xy - Motion;
        Confidence = ValidateHit(SurfaceHitSS, SurfaceHitSSPrev, ScreenCoordUV, NormalWS, RayDirectionWS, cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy, g_SSR.Attribs.DepthBufferThickness, SourceDepth);
        if (Confidence > 0.0) {
            ReflectionRadiance = LoadRadiance(int2(cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy * SurfaceHitSSPrev));
        }
#else
        Confidence = ValidateHit(SurfaceHitSS, ScreenCoordUV, NormalWS, RayDirectionWS, cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy, g_SSR.Attribs.DepthBufferThickness, SourceDepth);
        if (Confidence > 0.0) {
            SourceMotionRaw = HlslLoad(g_TextureMotion, SourcePixel, 0);
            ReflectionRadiance = LoadRadiance(SourcePixel);
        }
#endif
    }

    //TODO: Try to store inverse RayDirectionWS for more accuracy.
    TracedRay Output = {};
    Output.SourceMotionDisagreement = 0.0;
    if (Confidence > 0.0) {
        let ReceiverWS = (mul(float4(RayOriginVS, 1.0), cbCameraAttribs.g_CurrCamera.mViewInv)).xyz;
        Output.SourceMotionDisagreement = 1.0 - SourceHistoryWeight(SourcePixel, SourceDepth, SourceMotionRaw, ReceiverWS, normalize(NormalWS));
    }
    // DFX-17: radiance premultiplied by confidence, so averages of hits and misses keep both consistent.
    Output.Specular = float4(ReflectionRadiance * Confidence, Confidence);
    // PROVENANCE.md DFX-48: a ray that ends at or past the far plane, by the DFX-26 exit's
    // threshold, left through it. The initial advance and the DFX-18 pass-through step to a
    // cell boundary without bounding depth, so it may end well past the plane, where its
    // distance is infinite, NaN or finite but meaningless. It is stored HALF_MAX long, as far
    // as RGBA16F holds, along its direction; a longer ray before the plane is clamped to that.
    let RayLength = distance(SurfaceHitVS, RayOriginVS);
    let StoredLength = (IsCurrentBackground(SurfaceHitSS.z) ? HALF_MAX : min(RayLength, HALF_MAX));
    // DFX-60: a sharp GGX lobe at grazing incidence exceeds RGBA16F's finite range.
    // Clamp before conversion so reconstruction never divides by an infinite PDF.
    Output.DirectionPDF = float4(RayDirectionWS * StoredLength, min(RayDirectionVS.w, HALF_MAX));
    return Output;
}

void MarkDenoiserTileHit(uint TileIdx)
{
    if (g_TileHits[TileIdx].load() == 0u) {
        g_TileHits[TileIdx].store(1u);
    }
}

// Dispatched over the listed tiles of rays; the mask pass keeps the rays of
// every other tile zero. Records per-denoiser-tile hit presence directly with
// zero workgroup barriers so short-ray waves exit without stalling on 64-step
// sibling waves.
[shader("compute")]
[numthreads(SSR_TILE_SIZE, SSR_TILE_SIZE, 1)]
void ComputeIntersectionCS(uint3 WorkGroup : SV_GroupID,
                         uint3 Local : SV_GroupThreadID)
{
    let Tile = LoadListedTile(WorkGroup);
    let Ray = Tile.Origin + int2(Local.xy);
    let RaySize = dimensions(g_OutputRadiance);
    if (!Tile.Active || any(Ray >= int2(RaySize))) {
        return;
    }
    let Output = TraceRay(Ray);
    g_OutputRadiance.Store(Ray, Output.Specular);
    g_OutputRayDirectionPDF.Store(Ray, Output.DirectionPDF);
    if (Output.Specular.a > 0.0) {
        g_OutputSourceMotionDisagreement.Store(Ray, float4(Output.SourceMotionDisagreement));
        let ScreenSize = uint2(cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy);
        let Tiles = (ScreenSize + uint2(SSR_TILE_SIZE - 1u)) / uint(SSR_TILE_SIZE);
#if SSR_OPTION_HALF_RESOLUTION
        let DenoiserTile = uint2(Ray) / (uint(SSR_TILE_SIZE) / 2u);
        if (all(DenoiserTile < Tiles)) {
            MarkDenoiserTileHit(DenoiserTile.y * Tiles.x + DenoiserTile.x);
            let SpillX = (DenoiserTile.x + 1u < Tiles.x) && ((DenoiserTile.x + 1u) * (uint(SSR_TILE_SIZE) / 2u) >= RaySize.x);
            let SpillY = (DenoiserTile.y + 1u < Tiles.y) && ((DenoiserTile.y + 1u) * (uint(SSR_TILE_SIZE) / 2u) >= RaySize.y);
            if (SpillX) {
                MarkDenoiserTileHit(DenoiserTile.y * Tiles.x + (DenoiserTile.x + 1u));
            }
            if (SpillY) {
                MarkDenoiserTileHit((DenoiserTile.y + 1u) * Tiles.x + DenoiserTile.x);
            }
            if (SpillX && SpillY) {
                MarkDenoiserTileHit((DenoiserTile.y + 1u) * Tiles.x + (DenoiserTile.x + 1u));
            }
        }
#else
        let DenoiserTile = uint2(Tile.Origin / SSR_TILE_SIZE);
        MarkDenoiserTileHit(DenoiserTile.y * Tiles.x + DenoiserTile.x);
#endif
    }
}
