// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/Common/public/PostFX_Common.fxh
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.
// Only the declarations the ported passes use are present, in upstream order
// (CRNG, PCGHash, InitCRND, Rand, CombineRotators, the int2 IsInsideScreen
// overload and SampleCameraZFromDepthUC are omitted).

#ifndef _POST_FX_COMMON_FXH_
#define _POST_FX_COMMON_FXH_

#include "ShaderUtilities.slang"

#define M_PI                      3.14159265358979
#define M_HALF_PI                 1.57079632679490
#define M_EPSILON                 1e-3
#define M_GOLDEN_RATIO            1.61803398875
#define FLT_EPS                   5.960464478e-8
#define FLT_MAX                   3.402823466e+38
#define FLT_MIN                   1.175494351e-38
// PROVENANCE.md DFX-46: binary16's largest finite value, the bound of the
// colour the effects read and write.
#define HALF_MAX                  65504.0

float Luminance(float3 Color)
{
    return dot(Color, float3(0.299f, 0.587f, 0.114f));
}

uint ComputeHalfResolutionOffset(uint2 PixelCoord)
{
    // This is the packed matrix:
    //  0 1 2 3
    //  3 2 1 0
    //  1 0 3 2
    //  2 3 0 1
    let PackedOffsets = 1320229860u;
    let Idx = ((PixelCoord.x & 0x3u) << 3u) + ((PixelCoord.y & 0x3u) << 1u);
    return (PackedOffsets >> Idx) & 0x3u;
}

float Bayer4x4(uint2 SamplePos, uint FrameIndex)
{
    let SamplePosWrap = SamplePos & uint2(3u);
    let A = 2068378560u * (1u - (SamplePosWrap.x >> 1u)) + 1500172770u * (SamplePosWrap.x >> 1u);
    let B = (SamplePosWrap.y + ((SamplePosWrap.x & 1u) << 2u)) << 2u;
    let SampleOffset = FrameIndex;
    let Bayer = ((A >> B) + SampleOffset) & 0xFu;
    return float(Bayer) / 16.0;
}

float4 GetRotator(float Angle)
{
    let Sin = sin(Angle);
    let Cos = cos(Angle);
    return float4(Cos, Sin, -Sin, Cos);
}

float2 RotateVector(float4 Rotator, float2 Vec)
{
    return Vec.x * Rotator.xz + Vec.y * Rotator.yw;
}

float3 ProjectPosition(float3 Origin, float4x4 Transform)
{
    var Projected = mul(float4(Origin, 1.0), Transform);
    Projected = float4(Projected.xyz / Projected.w, Projected.w);
    Projected = float4(NormalizedDeviceXYToTexUV(Projected.xy), Projected.zw);
    Projected.z = NormalizedDeviceZToDepth(Projected.z);
    return Projected.xyz;
}

// PROVENANCE.md DFX-39: the end of the ray is clipped to the near plane (view Z `NearPlaneZ`)
// before it is projected. A ray heading towards the camera from nearer than its length otherwise
// ends behind the camera, where the projection mirrors its direction on the screen and in depth.
// A near plane left at 0 clips just in front of the camera plane, as Godot's bias does.
float3 ProjectDirection(float3 Origin, float3 Direction, float3 OriginSS, float4x4 Mat, float NearPlaneZ)
{
    let ClipZ = max(NearPlaneZ, 1e-5);
    var End = Origin + Direction;
    if (Direction.z < 0.0 && End.z < ClipZ) {
        // An origin on (or by rounding nearer than) the clip plane keeps no length.
        End = Origin + Direction * max((ClipZ - Origin.z) / Direction.z, 0.0);
    }
    return ProjectPosition(End, Mat) - OriginSS;
}

float3 InvProjectPosition(float3 Coord_, float4x4 Transform)
{
    var Coord = Coord_;
    Coord = float3(TexUVToNormalizedDeviceXY(Coord.xy), Coord.z);
    Coord.z = DepthToNormalizedDeviceZ(Coord.z);
    let Projected = mul(float4(Coord, 1.0), Transform);
    return Projected.xyz / Projected.w;
}

float3 ScreenXYDepthToViewSpace(float3 Coord, float4x4 Transform)
{
    let NDC = float3(TexUVToNormalizedDeviceXY(Coord.xy), DepthToCameraZ(Coord.z, Transform));
    // DFX-15: remove the projection's off-centre terms (TAA jitter), which ProjectPosition applies.
    return float3(NDC.z * (NDC.x - Transform[2][0]) / Transform[0][0], NDC.z * (NDC.y - Transform[2][1]) / Transform[1][1], NDC.z);
}

bool IsInsideScreen_f2(float2 PixelCoord, float2 Dimension)
{
    return PixelCoord.x >= 0.0 &&
           PixelCoord.y >= 0.0 &&
           PixelCoord.x < Dimension.x &&
           PixelCoord.y < Dimension.y;
}

int2 ClampScreenCoord(int2 PixelCoord, int2 Dimension)
{
    return clamp(PixelCoord, int2(0, 0), Dimension - int2(1, 1));
}

// PROVENANCE.md DFX-65: the previous frame's depth, loaded from the caller's
// depth buffer (PostFXContext::GetPreviousDepth).
float LoadPreviousDepth(DepthTexture2D Texture, int2 Location)
{
    return HlslLoadDepth(Texture, Location, 0);
}

// PROVENANCE.md DFX-70: the depth the previous camera gives the surface a
// current depth texel holds, its centre `UV` at `Depth`, which upstream's
// ComputeReprojectedDepth pass drew into a render-size target for every
// pixel. `CurrClipToPrevClip` (the previous camera's view-projection after
// the inverse of the current one's, the context's) carries the texel's
// clip position to the previous camera's in one product; the inverse's w,
// the reciprocal of a visible surface's positive clip w, cancels in the
// division and keeps the sign of the previous w. DFX-64: the centre, without
// upstream's jitter shift. DFX-32: a surface on or behind the previous
// camera's plane (clip w <= 0) had no depth in its frame; dividing by a
// negative w would mirror it to a depth as far in front. It takes the
// previous camera's near-plane depth, which the temporal passes read as
// disoccluded (IsAtOrNearerThanNearPlane).
float ReprojectDepth(float2 UV, float Depth, float4x4 CurrClipToPrevClip, float PrevNearPlaneDepth)
{
    let PrevClip = mul(float4(TexUVToNormalizedDeviceXY(UV), DepthToNormalizedDeviceZ(Depth), 1.0), CurrClipToPrevClip);
    if (!(PrevClip.w > 0.0)) {
        return PrevNearPlaneDepth;
    }
    return NormalizedDeviceZToDepth(PrevClip.z / PrevClip.w);
}

float ComputeSpatialWeight(float Distance, float Sigma)
{
    return exp(-(Distance) / (2.0 * Sigma * Sigma));
}

// PROVENANCE.md DFX-31 and DFX-32: whether `Position` lies on or behind the
// plane of the camera whose view-projection is `ViewProj` (clip w <= 0),
// where it has no place on that camera's screen or in its depth range.
bool IsOnOrBehindCameraPlane(float3 Position, float4x4 ViewProj)
{
    return (mul(float4(Position, 1.0), ViewProj)).w <= 0.0;
}

// PROVENANCE.md DFX-32: whether `Depth` lies on or nearer than the near plane
// of a camera whose near and far planes have depths `NearPlaneDepth` and
// `FarPlaneDepth`, where the camera drew nothing. ReprojectDepth gives the
// previous camera's near-plane depth for a surface on or behind that camera.
bool IsAtOrNearerThanNearPlane(float Depth, float NearPlaneDepth, float FarPlaneDepth)
{
    return (Depth - NearPlaneDepth) * (FarPlaneDepth - NearPlaneDepth) <= 0.0;
}

#endif // _POST_FX_COMMON_FXH_
