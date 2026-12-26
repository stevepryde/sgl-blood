// SPDX-License-Identifier: MIT OR Apache-2.0
// Adapted from DiligentFX SSR_ComputeTemporalAccumulation.fx at
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b. Copyright Diligent Graphics LLC,
// Apache License 2.0 (vendor/DiligentFX/License.txt).
// Camera and motion transport both end in the previous jittered pixel grid.
#include "BasicStructures.slang"
#include "PostFX_Common.slang"

// One uniform holds the constant buffer's two cameras, so the upstream
// g_CurrCamera and g_PrevCamera read as cbCameraAttribs.g_CurrCamera and
// cbCameraAttribs.g_PrevCamera. PROVENANCE.md DFX-70: with the transform
// from the current camera's clip space to the previous one's
// (FrameCameraAttribs, src/structures.rs).
struct CameraAttribsPair
{
    CameraAttribs g_CurrCamera;
    CameraAttribs g_PrevCamera;
    float4x4 mCurrClipToPrevClip;
};
[[vk::binding(0, 0)]] ConstantBuffer<CameraAttribsPair> cbCameraAttribs;
// cbuffer cbScreenSpaceReflectionAttribs, with what the host computed from it (DFX-70, DFX-71).
[[vk::binding(1, 0)]] ConstantBuffer<SSRConstants> g_SSR;

bool IsCurrentBackground(float Depth)
{
    return IsBackground(Depth, g_SSR.Attribs.FarPlaneDepth);
}

bool IsPreviousBackground(float Depth)
{
    return IsBackground(Depth, g_SSR.PrevFarPlaneDepth);
}

// PROVENANCE.md DFX-71: the motion vectors' texel with XY in NDC.
float4 NdcMotion(float4 Motion)
{
    return float4(Motion.xy * g_SSR.Attribs.MotionScale, Motion.zw);
}

// Matrices include their frame's jitter. A current depth texel already lies
// on the jittered grid: reproject directly in homogeneous clip space so
// infinite reversed-Z depth 0.0 (directions at infinity) never divides by w=0.
float2 PreviousCameraPixel(float2 PixelCenter, float Depth)
{
    let Texcoord = PixelCenter * cbCameraAttribs.g_CurrCamera.f4ViewportSize.zw;
    let PrevClip = mul(float4(TexUVToNormalizedDeviceXY(Texcoord), DepthToNormalizedDeviceZ(Depth), 1.0), cbCameraAttribs.mCurrClipToPrevClip);
    // PROVENANCE.md DFX-31: a point on or behind the previous camera's plane
    // was not on its screen. It lies a screen off, where ComputeReprojection
    // rejects it, rather than mirrored onto the screen by dividing by negative w.
    if (!(PrevClip.w > 0.0)) {
        return -cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy;
    }
    return NormalizedDeviceXYToTexUV(PrevClip.xy / PrevClip.w)
        * cbCameraAttribs.g_CurrCamera.f4ViewportSize.xy;
}

// G-buffer motion is unjittered current minus previous NDC. The difference
// between the sampling grids is added exactly once.
float2 PreviousMotionPixel(float2 Pixel, float2 MotionNDC)
{
    let Curr = cbCameraAttribs.g_CurrCamera;
    let Prev = cbCameraAttribs.g_PrevCamera;
    return Pixel - (MotionNDC + Curr.f2Jitter - Prev.f2Jitter) * F3NDC_XYZ_TO_UVD_SCALE.xy * Curr.f4ViewportSize.xy;
}

float PixelFootprintOverlap(float2 A, float2 B)
{
    let Extent = max(float2(1.0) - abs(A - B), float2(0.0));
    return Extent.x * Extent.y;
}

// Project the same reflected image with and without its estimated physical
// translation; a point behind the camera supplies no visible correspondence.
float VirtualImageOverlap(float3 ImageWS, float3 Translation, float2 SampleOffset)
{
    let Prev = cbCameraAttribs.g_PrevCamera;
    let Before = mul(float4(ImageWS, 1.0), Prev.mViewProj);
    let After = Before + mul(float4(Translation, 0.0), Prev.mViewProj);
    if (!(Before.w > 0.0 && After.w > 0.0)) { return 0.0; }
    let Offset = (After.xy / After.w - Before.xy / Before.w) * F3NDC_XYZ_TO_UVD_SCALE.xy * Prev.f4ViewportSize.xy;
    return PixelFootprintOverlap(SampleOffset, Offset);
}

// Exact algebraic equivalents of exp(-diff) > SSR_DISOCCLUSION_THRESHOLD (0.9)
// and exp(-diff) > SSR_DISOCCLUSION_THRESHOLD / 2.0 (0.45):
// -ln(0.9) = 0.10536051565782628, -ln(0.45) = 0.7985076962177716.
static const float SSR_DISOCCLUSION_REL_LIMIT = 0.10536051565782628;
static const float SSR_DISOCCLUSION_HALF_REL_LIMIT = 0.7985076962177716;

float DepthRelDiff(float CurrCameraZ_, float PrevCameraZ_)
{
    let CurrCameraZ = abs(CurrCameraZ_);
    let PrevCameraZ = abs(PrevCameraZ_);
    return abs(CurrCameraZ - PrevCameraZ) / max(max(CurrCameraZ, PrevCameraZ), 1e-6);
}

float ComputeDisocclusion(float CurrCameraZ_, float PrevCameraZ_)
{
    return exp(-DepthRelDiff(CurrCameraZ_, PrevCameraZ_));
}

// Evaluates depth disocclusion against `PrevDepthTex` at `PrevDepthPos`
// (in pixels on the previous frame's jittered depth grid, where texel (ix, iy)
// has center (ix + 0.5, iy + 0.5)). Always evaluates the nearest texel
// (preserving sharp silhouette cliffs and background boundaries) and, when
// all four bilinear taps are continuous non-background surfaces (no depth
// cliff > 2x across one texel), also evaluates the plane-exact bilinear
// device depth (device depth is affine in screen coordinates on any 3D plane
// under perspective projection, in both standard-Z and reversed-Z), taking
// the higher agreement (matches SGL3D D-152).
float PreviousDepthDisocclusion(DepthTexture2D PrevDepthTex, float2 PrevDepthPos, float ExpectedCamZ)
{
    let Dim = int2(dimensions(PrevDepthTex));
    let Last = Dim - int2(1);
    let Pos = PrevDepthPos - float2(0.5);
    let Base = int2(floor(Pos));
    let Frac = Pos - floor(Pos);
    let D00 = LoadPreviousDepth(PrevDepthTex, clamp(Base, int2(0), Last));
    let D10 = LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 0), int2(0), Last));
    let D01 = LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(0, 1), int2(0), Last));
    let D11 = LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 1), int2(0), Last));
    return PreviousTapsDisocclusion(D00, D10, D01, D11, Frac, ExpectedCamZ);
}

// PreviousDepthDisocclusion of the 2x2 previous depths D00 (its lower
// corner), D10, D01 and D11 about a position `Frac` beyond D00's centre.
float PreviousTapsDisocclusion(float D00, float D10, float D01, float D11, float2 Frac, float ExpectedCamZ)
{
    let Prev = cbCameraAttribs.g_PrevCamera;
    let NearX0 = (Frac.x >= 0.5 ? D10 : D00);
    let NearX1 = (Frac.x >= 0.5 ? D11 : D01);
    let Nearest = (Frac.y >= 0.5 ? NearX1 : NearX0);
    var BestDiff = 1e30;
    if (!IsPreviousBackground(Nearest)) {
        BestDiff = DepthRelDiff(ExpectedCamZ, DepthToCameraZ(Nearest, Prev.mProj));
    }
    if (!IsPreviousBackground(D00) && !IsPreviousBackground(D10) && !IsPreviousBackground(D01) && !IsPreviousBackground(D11))
    {
        let Z00 = abs(DepthToCameraZ(D00, Prev.mProj));
        let Z10 = abs(DepthToCameraZ(D10, Prev.mProj));
        let Z01 = abs(DepthToCameraZ(D01, Prev.mProj));
        let Z11 = abs(DepthToCameraZ(D11, Prev.mProj));
        let MinZ = min(min(Z00, Z10), min(Z01, Z11));
        let MaxZ = max(max(Z00, Z10), max(Z01, Z11));
        if (MinZ > 0.0 && MaxZ <= MinZ * 2.0)
        {
            let InterpD = lerp(lerp(D00, D10, Frac.x), lerp(D01, D11, Frac.x), Frac.y);
            let InterpZ = DepthToCameraZ(InterpD, Prev.mProj);
            BestDiff = min(BestDiff, DepthRelDiff(ExpectedCamZ, InterpZ));
        }
    }
    return (BestDiff < 1e29 ? exp(-BestDiff) : 0.0);
}

// Fast exact predicate for PreviousDepthDisocclusion(...) > exp(-MaxRelDiff):
// checks the nearest previous-depth texel first (1 load, 1 DepthToCameraZ,
// 0 exp), loading the other three bilinear corners only when the nearest tap
// fails and plane-exact bilinear depth is needed.
bool PreviousDepthAgrees(DepthTexture2D PrevDepthTex, float2 PrevDepthPos, float ExpectedCamZ, float MaxRelDiff)
{
    let Prev = cbCameraAttribs.g_PrevCamera;
    let Dim = int2(dimensions(PrevDepthTex));
    let Last = Dim - int2(1);
    let Pos = PrevDepthPos - float2(0.5);
    let Base = int2(floor(Pos));
    let Frac = Pos - floor(Pos);
    let NearOffset = int2((Frac.x >= 0.5 ? 1 : 0), (Frac.y >= 0.5 ? 1 : 0));
    let NearDepth = LoadPreviousDepth(PrevDepthTex, clamp(Base + NearOffset, int2(0), Last));
    if (!IsPreviousBackground(NearDepth)
        && DepthRelDiff(ExpectedCamZ, DepthToCameraZ(NearDepth, Prev.mProj)) < MaxRelDiff)
    {
        return true;
    }
    if (IsPreviousBackground(NearDepth)) {
        return false;
    }
    let D00 = (all(NearOffset == int2(0, 0)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base, int2(0), Last)));
    let D10 = (all(NearOffset == int2(1, 0)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 0), int2(0), Last)));
    let D01 = (all(NearOffset == int2(0, 1)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(0, 1), int2(0), Last)));
    let D11 = (all(NearOffset == int2(1, 1)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 1), int2(0), Last)));
    if (!IsPreviousBackground(D00) && !IsPreviousBackground(D10) && !IsPreviousBackground(D01) && !IsPreviousBackground(D11))
    {
        let Z00 = abs(DepthToCameraZ(D00, Prev.mProj));
        let Z10 = abs(DepthToCameraZ(D10, Prev.mProj));
        let Z01 = abs(DepthToCameraZ(D01, Prev.mProj));
        let Z11 = abs(DepthToCameraZ(D11, Prev.mProj));
        let MinZ = min(min(Z00, Z10), min(Z01, Z11));
        let MaxZ = max(max(Z00, Z10), max(Z01, Z11));
        if (MinZ > 0.0 && MaxZ <= MinZ * 2.0)
        {
            let InterpD = lerp(lerp(D00, D10, Frac.x), lerp(D01, D11, Frac.x), Frac.y);
            let InterpZ = DepthToCameraZ(InterpD, Prev.mProj);
            return DepthRelDiff(ExpectedCamZ, InterpZ) < MaxRelDiff;
        }
    }
    return false;
}

// Fast exact predicate for PreviousSourceDepthDisocclusion(...) > SSR_DISOCCLUSION_THRESHOLD:
// checks the nearest previous-depth texel first (1 load, 1 DepthToCameraZ, 0 exp),
// loading the remaining 3 corners of the 2x2 footprint only at silhouette edges.
bool PreviousSourceDepthAgrees(DepthTexture2D PrevDepthTex, float2 PrevDepthPos, float ExpectedCamZ)
{
    let Prev = cbCameraAttribs.g_PrevCamera;
    let Dim = int2(dimensions(PrevDepthTex));
    let Last = Dim - int2(1);
    let Pos = PrevDepthPos - float2(0.5);
    let Base = int2(floor(Pos));
    let Frac = Pos - floor(Pos);
    let NearOffset = int2((Frac.x >= 0.5 ? 1 : 0), (Frac.y >= 0.5 ? 1 : 0));
    let NearDepth = LoadPreviousDepth(PrevDepthTex, clamp(Base + NearOffset, int2(0), Last));
    if (!IsPreviousBackground(NearDepth)
        && DepthRelDiff(ExpectedCamZ, DepthToCameraZ(NearDepth, Prev.mProj)) < SSR_DISOCCLUSION_REL_LIMIT)
    {
        return true;
    }
    let D00 = (all(NearOffset == int2(0, 0)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base, int2(0), Last)));
    let D10 = (all(NearOffset == int2(1, 0)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 0), int2(0), Last)));
    let D01 = (all(NearOffset == int2(0, 1)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(0, 1), int2(0), Last)));
    let D11 = (all(NearOffset == int2(1, 1)) ? NearDepth : LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 1), int2(0), Last)));
    let B00 = IsPreviousBackground(D00);
    let B10 = IsPreviousBackground(D10);
    let B01 = IsPreviousBackground(D01);
    let B11 = IsPreviousBackground(D11);
    var Z00 = 0.0;
    var Z10 = 0.0;
    var Z01 = 0.0;
    var Z11 = 0.0;
    if (!B00) {
        Z00 = DepthToCameraZ(D00, Prev.mProj);
        if (DepthRelDiff(ExpectedCamZ, Z00) < SSR_DISOCCLUSION_REL_LIMIT) { return true; }
    }
    if (!B10) {
        Z10 = DepthToCameraZ(D10, Prev.mProj);
        if (DepthRelDiff(ExpectedCamZ, Z10) < SSR_DISOCCLUSION_REL_LIMIT) { return true; }
    }
    if (!B01) {
        Z01 = DepthToCameraZ(D01, Prev.mProj);
        if (DepthRelDiff(ExpectedCamZ, Z01) < SSR_DISOCCLUSION_REL_LIMIT) { return true; }
    }
    if (!B11) {
        Z11 = DepthToCameraZ(D11, Prev.mProj);
        if (DepthRelDiff(ExpectedCamZ, Z11) < SSR_DISOCCLUSION_REL_LIMIT) { return true; }
    }
    if (!B00 && !B10 && !B01 && !B11)
    {
        let A00 = abs(Z00);
        let A10 = abs(Z10);
        let A01 = abs(Z01);
        let A11 = abs(Z11);
        let MinZ = min(min(A00, A10), min(A01, A11));
        let MaxZ = max(max(A00, A10), max(A01, A11));
        if (MinZ > 0.0 && MaxZ <= MinZ * 2.0)
        {
            let InterpD = lerp(lerp(D00, D10, Frac.x), lerp(D01, D11, Frac.x), Frac.y);
            let InterpZ = DepthToCameraZ(InterpD, Prev.mProj);
            if (DepthRelDiff(ExpectedCamZ, InterpZ) < SSR_DISOCCLUSION_REL_LIMIT) {
                return true;
            }
        }
    }
    return false;
}

// Like PreviousDepthDisocclusion, for reflected-source visibility validation
// (SourceHistoryWeight): at a stationary silhouette edge under raster jitter,
// `PrevDepthPos` can shift across the sub-pixel boundary onto a background
// texel while an adjacent tap in its 2x2 bilinear footprint still holds the
// same surface depth. Taking the best agreement among the 2x2 taps (plus the
// plane-exact bilinear depth on continuous surfaces) avoids false history
// discards along jittered silhouettes while still rejecting newly appearing
// surfaces whose entire 2x2 footprint held background or another depth.
float PreviousSourceDepthDisocclusion(DepthTexture2D PrevDepthTex, float2 PrevDepthPos, float ExpectedCamZ)
{
    let Prev = cbCameraAttribs.g_PrevCamera;
    let Dim = int2(dimensions(PrevDepthTex));
    let Last = Dim - int2(1);
    let Pos = PrevDepthPos - float2(0.5);
    let Base = int2(floor(Pos));
    let Frac = Pos - floor(Pos);
    let D00 = LoadPreviousDepth(PrevDepthTex, clamp(Base, int2(0), Last));
    let D10 = LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 0), int2(0), Last));
    let D01 = LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(0, 1), int2(0), Last));
    let D11 = LoadPreviousDepth(PrevDepthTex, clamp(Base + int2(1, 1), int2(0), Last));
    var Weight = 0.0;
    if (!IsPreviousBackground(D00)) { Weight = max(Weight, ComputeDisocclusion(ExpectedCamZ, DepthToCameraZ(D00, Prev.mProj))); }
    if (!IsPreviousBackground(D10)) { Weight = max(Weight, ComputeDisocclusion(ExpectedCamZ, DepthToCameraZ(D10, Prev.mProj))); }
    if (!IsPreviousBackground(D01)) { Weight = max(Weight, ComputeDisocclusion(ExpectedCamZ, DepthToCameraZ(D01, Prev.mProj))); }
    if (!IsPreviousBackground(D11)) { Weight = max(Weight, ComputeDisocclusion(ExpectedCamZ, DepthToCameraZ(D11, Prev.mProj))); }
    if (!IsPreviousBackground(D00) && !IsPreviousBackground(D10) && !IsPreviousBackground(D01) && !IsPreviousBackground(D11))
    {
        let Z00 = abs(DepthToCameraZ(D00, Prev.mProj));
        let Z10 = abs(DepthToCameraZ(D10, Prev.mProj));
        let Z01 = abs(DepthToCameraZ(D01, Prev.mProj));
        let Z11 = abs(DepthToCameraZ(D11, Prev.mProj));
        let MinZ = min(min(Z00, Z10), min(Z01, Z11));
        let MaxZ = max(max(Z00, Z10), max(Z01, Z11));
        if (MinZ > 0.0 && MaxZ <= MinZ * 2.0)
        {
            let InterpD = lerp(lerp(D00, D10, Frac.x), lerp(D01, D11, Frac.x), Frac.y);
            let InterpZ = DepthToCameraZ(InterpD, Prev.mProj);
            Weight = max(Weight, ComputeDisocclusion(ExpectedCamZ, InterpZ));
        }
    }
    return Weight;
}
