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

void SpdResetAtomicCounter(uint slice)
{
    SPD_ResetAtomicCounter();
}

groupshared float spdIntermediateR[16][16];
groupshared float spdIntermediateG[16][16];
groupshared float spdIntermediateB[16][16];
groupshared float spdIntermediateA[16][16];

static const int DIFFERENCE = 0;
static const int SIGN_SUM = 1;
static const int MIP0_INDICATOR = 2;

struct SampleSet
{
    float fSamples[SHADING_CHANGE_SET_SIZE];
};

static const int2 iSampleOffsets[5] = {int2(0,0), int2(-1,0), int2(1,0), int2(0, -1), int2(0,1)};

void CompareSwap(inout float a, inout float b)
{
    float lo = min(a, b);
    b = max(a, b);
    a = lo;
}

void SortSet(inout SampleSet fSet)
{
    CompareSwap(fSet.fSamples[0], fSet.fSamples[3]);
    CompareSwap(fSet.fSamples[1], fSet.fSamples[4]);
    CompareSwap(fSet.fSamples[0], fSet.fSamples[2]);
    CompareSwap(fSet.fSamples[1], fSet.fSamples[3]);
    CompareSwap(fSet.fSamples[0], fSet.fSamples[1]);
    CompareSwap(fSet.fSamples[2], fSet.fSamples[4]);
    CompareSwap(fSet.fSamples[1], fSet.fSamples[2]);
    CompareSwap(fSet.fSamples[3], fSet.fSamples[4]);
    CompareSwap(fSet.fSamples[2], fSet.fSamples[3]);
}

float ComputeMinimumDifference(int2 iPxPos, SampleSet fSet0_, SampleSet fSet1_)
{
    var fSet0 = fSet0_;
    var fSet1 = fSet1_;
    float fMinDiff = FSR3UPSCALER_FP16_MAX - 1;
    SortSet(fSet0);
    SortSet(fSet1);

    // Shift the sorted heads instead of dynamically indexing private arrays.
    // The SDK tests the *updated* first head when advancing the second.
    let endA = fSet0.fSamples[4];
    let endB = fSet1.fSamples[4];
    var a = float4(fSet0.fSamples[0], fSet0.fSamples[1], fSet0.fSamples[2], fSet0.fSamples[3]);
    var b = float4(fSet1.fSamples[0], fSet1.fSamples[1], fSet1.fSamples[2], fSet1.fSamples[3]);
    if (min(endA, endB) > FSR3UPSCALER_FP32_MIN) {
        [ForceUnroll]
        for (int i = 0; i < SHADING_CHANGE_SET_SIZE; i++) {
            let delta = a.x - b.x;
            if (!(abs(delta) > FSR3UPSCALER_FP16_MIN)) {
                return 0.0f;
            }
            let diff = sign(delta) * (1.0f - MinDividedByMax(a.x, b.x));
            fMinDiff = abs(diff) < abs(fMinDiff) ? diff : fMinDiff;
            a = a.x < b.x ? float4(a.yzw, endA) : a;
            b = a.x >= b.x ? float4(b.yzw, endB) : b;
        }
    }
    return fMinDiff * float(fMinDiff < (FSR3UPSCALER_FP16_MAX - 1));
}

SampleSet GetCurrentLumaBilinearSamples(float2 fUv)
{
    float2 fUvJittered = fUv + Jitter() / float2(RenderSize());
    int2 iBasePos = int2(floor(fUvJittered * float2(RenderSize())));

    SampleSet fSet = {};

    [ForceUnroll]
    for (int iSampleIndex = 0; iSampleIndex < SHADING_CHANGE_SET_SIZE; iSampleIndex++) {
        int2 iSamplePos = ClampLoad(iBasePos, iSampleOffsets[iSampleIndex], RenderSize());
        fSet.fSamples[iSampleIndex] = LoadCurrentLuma(uint2(iSamplePos)) * Exposure();
        fSet.fSamples[iSampleIndex] = max(fSet.fSamples[iSampleIndex], FSR3UPSCALER_EPSILON);
    }

    return fSet;
}

struct PreviousLumaBilinearSamplesData
{
    SampleSet fSet;
    bool bIsExistingSample;
};

PreviousLumaBilinearSamplesData GetPreviousLumaBilinearSamples(float2 fUv, float2 fMotionVector)
{
    PreviousLumaBilinearSamplesData data = {};

    float2 fUvJittered = fUv + PreviousFrameJitter() / float2(PreviousFrameRenderSize());
    float2 fReprojectedUv = fUvJittered + fMotionVector;

    data.bIsExistingSample = IsUvInside(fReprojectedUv);

    if (data.bIsExistingSample) {

        int2 iBasePos = int2(floor(fReprojectedUv * float2(PreviousFrameRenderSize())));

        [ForceUnroll]
        for (int iSampleIndex = 0; iSampleIndex < SHADING_CHANGE_SET_SIZE; iSampleIndex++) {

            int2 iSamplePos = ClampLoad(iBasePos, iSampleOffsets[iSampleIndex], PreviousFrameRenderSize());
            data.fSet.fSamples[iSampleIndex] = LoadPreviousLuma(uint2(iSamplePos)) * DeltaPreExposure() * Exposure();
            data.fSet.fSamples[iSampleIndex] = max(data.fSet.fSamples[iSampleIndex], FSR3UPSCALER_EPSILON);
        }
    }

    return data;
}

float ComputeDiff(int2 iPxPos, float2 fUv, float2 fMotionVector)
{
    float fMinDiff = 0.0f;

    SampleSet fCurrentSamples = GetCurrentLumaBilinearSamples(fUv);
    PreviousLumaBilinearSamplesData previousData = GetPreviousLumaBilinearSamples(fUv, fMotionVector);

    if (previousData.bIsExistingSample) {
        fMinDiff = ComputeMinimumDifference(iPxPos, fCurrentSamples, previousData.fSet);
    }

    return fMinDiff;
}

float4 SpdLoadSourceImage(int2 iPxPos_, uint slice)
{
    let iPxPos = float2(iPxPos_);
    int2 iPxSamplePos = ClampLoad(int2(iPxPos), int2(0, 0), int2(RenderSize()));
    float2 fDilatedMotionVector = LoadDilatedMotionVector(uint2(iPxSamplePos));
    float2 fUv = (float2(iPxSamplePos) + 0.5f) / float2(RenderSize());

    float fScaledAndSignedLumaDiff = ComputeDiff(iPxSamplePos, fUv, fDilatedMotionVector);

    float4 fOutput = float4(0.0f, 0.0f, 0.0f, 0.0f);
    fOutput[DIFFERENCE]     = fScaledAndSignedLumaDiff;
    fOutput[SIGN_SUM]       = (fScaledAndSignedLumaDiff != 0.0f) ? sign(fScaledAndSignedLumaDiff) : 0.0f;
    fOutput[MIP0_INDICATOR] = 1.0f;

    return fOutput;
}

float4 SpdLoad(int2 tex, uint slice)
{
    // Only the luma tail reads back a mip.
    return float4(0);
}

float4 SpdReduce4(float4 v0, float4 v1, float4 v2, float4 v3)
{
    return (v0 + v1 + v2 + v3) * 0.25f;
}

void SpdStore(int2 pix, float4 outValue, uint index, uint slice)
{
    if (index >= uint(iShadingChangeMipStart))
    {
        StorePyramid(pix, outValue.xy, index);
    }
}

float4 SpdLoadIntermediate(uint x, uint y)
{
    return float4(
        spdIntermediateR[x][y],
        spdIntermediateG[x][y],
        spdIntermediateB[x][y],
        spdIntermediateA[x][y]);
}
void SpdStoreIntermediate(uint x, uint y, float4 value)
{
    spdIntermediateR[x][y] = value.x;
    spdIntermediateG[x][y] = value.y;
    spdIntermediateB[x][y] = value.z;
    spdIntermediateA[x][y] = value.w;
}

#include "ffx_spd.slang"

void ComputeShadingChangePyramid(uint3 WorkGroupId, uint LocalThreadIndex)
{
    SpdDownsample(
        uint2(WorkGroupId.xy),
        uint(LocalThreadIndex),
        uint(MipCount()),
        uint(NumWorkGroups()),
        uint(WorkGroupId.z),
        uint2(WorkGroupOffset()));
}
