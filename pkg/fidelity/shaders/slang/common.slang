// SPDX-License-Identifier: MIT
// This file is part of the FidelityFX SDK.
//
// Copyright (C) 2024 Advanced Micro Devices, Inc.
// Copyright (c) 2026 Steve Pryde (Rust/WGSL port and tooling).
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files(the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and /or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions :
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

static const float FSR3UPSCALER_FP16_MIN = 6.10e-05f;
static const float FSR3UPSCALER_FP16_MAX = 65504.0f;
static const float FSR3UPSCALER_EPSILON = FSR3UPSCALER_FP16_MIN;
static const float FSR3UPSCALER_TONEMAP_EPSILON = FSR3UPSCALER_FP16_MIN;
static const float FSR3UPSCALER_FP32_MAX = 3.402823466e+38f;
static const float FSR3UPSCALER_FP32_MIN = 1.175494351e-38f;

float3 Tonemap(float3 fRgb)
{
    return fRgb / float3(ffxMax(ffxMax(0.f, fRgb.r), ffxMax(fRgb.g, fRgb.b)) + 1.f);
}

float3 InverseTonemap(float3 fRgb)
{
    return fRgb / float3(ffxMax(FSR3UPSCALER_TONEMAP_EPSILON, 1.f - ffxMax(fRgb.r, ffxMax(fRgb.g, fRgb.b))));
}

#ifdef BIND_CB_FSR3UPSCALER
// Reconstructed depth usage
static const float fReconstructedDepthBilinearWeightThreshold = FSR3UPSCALER_EPSILON * 10;

// Accumulation
static const float fUpsampleLanczosWeightScale = 1.0f / 16.0f;
static const float fAverageLanczosWeightPerFrame = 0.74f * fUpsampleLanczosWeightScale; // Average lanczos weight for jitter accumulated samples

#define SHADING_CHANGE_SET_SIZE 5
static const int iShadingChangeMipStart = 0;

static const float fLockThreshold = 1.0f;
static const float fLockMax = 2.0f;

static const int REACTIVE = 0;
static const int DISOCCLUSION = 1;
static const int SHADING_CHANGE = 2;
static const int ACCUMULATION = 3;

static const int FRAME_INFO_EXPOSURE = 0;
static const int FRAME_INFO_LOG_LUMA = 1;
static const int FRAME_INFO_SCENE_AVERAGE_LUMA = 2;

float ReconstructedDepthMvPxThreshold(float fNearestDepthInMeters)
{
    return lerp(0.25f, 0.75f, clamp(fNearestDepthInMeters / 100.0f, 0.0f, 1.0f));
}

int2 ShadingChangeRenderSize()
{ return int2(float2(RenderSize()) * 0.5f); }
int2 ShadingChangeMaxRenderSize()
{ return int2(float2(MaxRenderSize()) * 0.5f); }

static const float resetAutoExposureAverageSmoothing = 1e4f;
struct AccumulationPassCommonParams
{
    int2 iPxHrPos;
    float2 fHrUv;
    float2 fLrUvJittered;
    float2 fLrUv_HwSampler;
    float2 fMotionVector;
    float2 fReprojectedHrUv;
    float f4KVelocity;
    float fDisocclusion;
    float fReactiveMask;
    float fShadingChange;
    float fAccumulation;
    float fLumaInstabilityFactor;
    float fFarthestDepthInMeters;

    bool bIsExistingSample;
    bool bIsNewSample;
};
float Get4KVelocity(float2 fMotionVector)
{
    return length(fMotionVector * float2(3840.0f, 2160.0f));
}
struct RectificationBox
{
    float3 boxCenter;
    float3 boxVec;
    float3 aabbMin;
    float3 aabbMax;
    float fBoxCenterWeight;
};
struct AccumulationPassData
{
    RectificationBox clippingBox;
    float3 rgbMin;
    float3 rgbMax;
    float3 fUpsampledColor;
    float fUpsampledWeight;
    float3 fHistoryColor;
    float fHistoryWeight;
    float fLock;
    float fLockContributionThisFrame;
};

void RectificationBoxAddInitialSample(inout RectificationBox rectificationBox, float3 colorSample, float fSampleWeight)
{
    rectificationBox.aabbMin = colorSample;
    rectificationBox.aabbMax = colorSample;

    float3 weightedSample = colorSample * fSampleWeight;
    rectificationBox.boxCenter = weightedSample;
    rectificationBox.boxVec = colorSample * weightedSample;
    rectificationBox.fBoxCenterWeight = fSampleWeight;
}

void RectificationBoxAddSample(bool bInitialSample, inout RectificationBox rectificationBox, float3 colorSample, float fSampleWeight)
{
    if (bInitialSample) {
        RectificationBoxAddInitialSample(rectificationBox, colorSample, fSampleWeight);
    } else {
        rectificationBox.aabbMin = ffxMin(rectificationBox.aabbMin, colorSample);
        rectificationBox.aabbMax = ffxMax(rectificationBox.aabbMax, colorSample);

        float3 weightedSample = colorSample * fSampleWeight;
        rectificationBox.boxCenter += weightedSample;
        rectificationBox.boxVec += colorSample * weightedSample;
        rectificationBox.fBoxCenterWeight += fSampleWeight;
    }
}

void RectificationBoxComputeVarianceBoxData(inout RectificationBox rectificationBox)
{
    rectificationBox.fBoxCenterWeight = abs(rectificationBox.fBoxCenterWeight) > float(FSR3UPSCALER_FP32_MIN) ? rectificationBox.fBoxCenterWeight : float(1.f);
    rectificationBox.boxCenter /= rectificationBox.fBoxCenterWeight;
    rectificationBox.boxVec /= rectificationBox.fBoxCenterWeight;
    float3 stdDev = sqrt(abs(rectificationBox.boxVec - rectificationBox.boxCenter * rectificationBox.boxCenter));
    rectificationBox.boxVec = stdDev;
}

float MinDividedByMax(float v0, float v1)
{
    float m = ffxMax(v0, v1);
    return m != 0 ? ffxMin(v0, v1) / m : 0;
}

float3 YCoCgToRGB(float3 fYCoCg)
{
    float3 fRgb = {};

    fRgb = float3(
        fYCoCg.x + fYCoCg.y - fYCoCg.z,
        fYCoCg.x + fYCoCg.z,
        fYCoCg.x - fYCoCg.y - fYCoCg.z);

    return fRgb;
}

float3 RGBToYCoCg(float3 fRgb)
{
    float3 fYCoCg = {};

    fYCoCg = float3(
        0.25f * fRgb.r + 0.5f * fRgb.g + 0.25f * fRgb.b,
        0.5f * fRgb.r - 0.5f * fRgb.b,
        -0.25f * fRgb.r + 0.5f * fRgb.g - 0.25f * fRgb.b);

    return fYCoCg;
}

float RGBToLuma(float3 fLinearRgb)
{
    return dot(fLinearRgb, float3(0.2126f, 0.7152f, 0.0722f));
}

float2 ClampUv(float2 fUv, int2 iTextureSize, int2 iResourceSize)
{
    float2 fSampleLocation = fUv * float2(iTextureSize);
    float2 fClampedLocation = ffxMax(float2(0.5f, 0.5f), ffxMin(fSampleLocation, float2(iTextureSize) - float2(0.5f, 0.5f)));
    float2 fClampedUv = fClampedLocation / float2(iResourceSize);

    return fClampedUv;
}

bool IsOnScreen(int2 pos, int2 size)
{
    return all(uint2(pos) < uint2(size));
}

float ComputeAutoExposureFromLavg(float Lavg_)
{
    float Lavg = Lavg_;
    Lavg = exp(Lavg);

    float S = 100.0f; //ISO arithmetic speed
    float K = 12.5f;
    float ExposureISO100 = log2((Lavg * S) / K);

    float q = 0.65f;
    float Lmax = (78.0f / (q * S)) * ffxPow(2.0f, ExposureISO100);

    return 1 / Lmax;
}

int2 ComputeHrPosFromLrPos(int2 iPxLrPos)
{
    float2 fSrcJitteredPos = float2(iPxLrPos) + 0.5f - Jitter();
    float2 fLrPosInHr = (fSrcJitteredPos / float2(RenderSize())) * float2(UpscaleSize());
    int2 iPxHrPos = int2(floor(fLrPosInHr));
    return iPxHrPos;
}

float GetViewSpaceDepth(float fDeviceDepth)
{
    float4 fDeviceToViewDepth = DeviceToViewSpaceTransformFactors();

    // fDeviceToViewDepth details found in ffx_fsr3upscaler.cpp
    return (fDeviceToViewDepth[1] / (fDeviceDepth - fDeviceToViewDepth[0]));
}

float GetViewSpaceDepthInMeters(float fDeviceDepth)
{
    return GetViewSpaceDepth(fDeviceDepth) * ViewSpaceToMetersFactor();
}

struct BilinearSamplingData
{
    int2 iOffsets[4];
    float fWeights[4];
    int2 iBasePos;
};

BilinearSamplingData GetBilinearSamplingData(float2 fUv, int2 iSize)
{
    BilinearSamplingData data = {};

    float2 fPxSample = (fUv * float2(iSize)) - float2(0.5f, 0.5f);
    data.iBasePos = int2(floor(fPxSample));
    float2 fPxFrac = ffxFract(fPxSample);

    data.iOffsets[0] = int2(0, 0);
    data.iOffsets[1] = int2(1, 0);
    data.iOffsets[2] = int2(0, 1);
    data.iOffsets[3] = int2(1, 1);

    data.fWeights[0] = (1 - fPxFrac.x) * (1 - fPxFrac.y);
    data.fWeights[1] = (fPxFrac.x) * (1 - fPxFrac.y);
    data.fWeights[2] = (1 - fPxFrac.x) * (fPxFrac.y);
    data.fWeights[3] = (fPxFrac.x) * (fPxFrac.y);

    return data;
}

float MinDividedByMax(float v0, float v1, float fOnZeroReturnValue)
{
    float m = max(v0, v1);
    return m != 0 ? min(v0, v1) / m : fOnZeroReturnValue;
}
bool IsUvInside(float2 fUv)
{
    return (fUv.x >= 0.0f && fUv.x <= 1.0f) && (fUv.y >= 0.0f && fUv.y <= 1.0f);
}
int2 ClampLoad(int2 iPxSample, int2 iPxOffset, int2 iTextureSize)
{
    int2 result = iPxSample + iPxOffset;
    result.x = max(0, min(result.x, iTextureSize.x - 1));
    result.y = max(0, min(result.y, iTextureSize.y - 1));
    return result;
}
#endif
