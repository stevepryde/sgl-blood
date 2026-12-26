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

float ComputeDisocclusions(float2 fUv, float2 fMotionVector_, float fCurrentDepthViewSpace)
{
    float2 fMotionVector = fMotionVector_;
    float fNearestDepthInMeters = min(fCurrentDepthViewSpace * ViewSpaceToMetersFactor(), FSR3UPSCALER_FP16_MAX);
    float fReconstructedDeptMvThreshold = ReconstructedDepthMvPxThreshold(fNearestDepthInMeters);

    fMotionVector *= float(Get4KVelocity(fMotionVector) > fReconstructedDeptMvThreshold);

    float2 fReprojectedUv = fUv + fMotionVector;
    BilinearSamplingData bilinearInfo = GetBilinearSamplingData(fReprojectedUv, RenderSize());

    float fDisocclusion = 0.0f;
    float fWeightSum = 0.0f;
    bool bPotentialDisocclusion = true;

    [ForceUnroll]
    for (int iSampleIndex = 0; iSampleIndex < 4; iSampleIndex++)
    {

        int2 iOffset = bilinearInfo.iOffsets[iSampleIndex];
        int2 iSamplePos = ClampLoad(bilinearInfo.iBasePos, iOffset, int2(RenderSize()));

        if (bPotentialDisocclusion) {
            float fWeight = bilinearInfo.fWeights[iSampleIndex];
            if (fWeight > fReconstructedDepthBilinearWeightThreshold) {

                float fPrevNearestDepthViewSpace = GetViewSpaceDepth(LoadReconstructedPrevDepth(uint2(iSamplePos)));
                float fDepthDifference = fCurrentDepthViewSpace - fPrevNearestDepthViewSpace;

                bPotentialDisocclusion = bPotentialDisocclusion && (fDepthDifference > FSR3UPSCALER_FP32_MIN);

                if (bPotentialDisocclusion) {
                    float fHalfViewportWidth = length(float2(RenderSize()) * 0.5f);
                    float fDepthThreshold = max(fCurrentDepthViewSpace, fPrevNearestDepthViewSpace);

                    float Ksep = 1.37e-05f;
                    float fRequiredDepthSeparation = Ksep * fHalfViewportWidth * fDepthThreshold;

                    fDisocclusion += ffxSaturate(float(fRequiredDepthSeparation / fDepthDifference)) * fWeight;
                    fWeightSum += fWeight;
                }
            }
        }
    }

    fDisocclusion = (bPotentialDisocclusion && fWeightSum > 0) ? ffxSaturate(1.0f - fDisocclusion / fWeightSum) : 0.0f;

    return fDisocclusion;
}

float ComputeMotionDivergence(float2 fUv, float2 fMotionVector, float fCurrentDepthSample)
{
    int2 iPxReprojectedPos = int2((fUv + fMotionVector) * float2(RenderSize()));
    float fReprojectedDepth = LoadDilatedDepth(uint2(iPxReprojectedPos));
    float2 fReprojectedMotionVector = LoadDilatedMotionVector(uint2(iPxReprojectedPos));

    float fReprojectedVelocity = Get4KVelocity(fReprojectedMotionVector);
    float f4KVelocity = Get4KVelocity(fMotionVector);

    float fMaxLen = max(length(fMotionVector), length(fReprojectedMotionVector));

    float fNucleusDepthInMeters = GetViewSpaceDepthInMeters(fReprojectedDepth);
    float fCurrentDepthInMeters = GetViewSpaceDepthInMeters(fCurrentDepthSample);

    float fDistanceFactor = MinDividedByMax(fNucleusDepthInMeters, fCurrentDepthInMeters);
    float fVelocityFactor = ffxSaturate(f4KVelocity / 10.0f);
    float fMotionVectorFieldConfidence = (1.0f - ffxSaturate(fReprojectedVelocity / f4KVelocity)) * fDistanceFactor * fVelocityFactor;

    return fMotionVectorFieldConfidence;
}

float DilateReactiveMasks(int2 iPxPos, float2 fUv)
{
    float fDilatedReactiveMasks = 0.0f;

    [ForceUnroll]
    for (int y = -1; y <= 1; y++)
    {
        [ForceUnroll]
        for (int x = -1; x <= 1; x++)
        {
            int2 sampleCoord = ClampLoad(iPxPos, int2(x, y), int2(RenderSize()));
            fDilatedReactiveMasks = max(fDilatedReactiveMasks, LoadReactiveMask(uint2(sampleCoord)));
        }
    }

    return fDilatedReactiveMasks;
}

float DilateTransparencyAndCompositionMasks(int2 iPxPos, float2 fUv)
{
    float2 fUvTransparencyAndCompositionMask = ClampUv(fUv, RenderSize(), GetTransparencyAndCompositionMaskResourceDimensions());
    return SampleTransparencyAndCompositionMask(fUvTransparencyAndCompositionMask);
}

float ComputeThinFeatureConfidence(int2 iPxPos)
{
    /*
     1 2 3
     4 0 5
     6 7 8
    */

    static const int iNucleusIndex = 0;
    static const int iSampleCount = 9;
    int2 iSampleOffsets[iSampleCount] = {
        int2(0,0),
        int2(-1, -1),
        int2(0, -1),
        int2(1, -1),
        int2(-1,0),
        int2(1,0),
        int2(-1,1),
        int2(0,1),
        int2(1,1),
    };

    float fSamples[iSampleCount];

    float fLumaMin = FSR3UPSCALER_FP32_MAX;
    float fLumaMax = FSR3UPSCALER_FP32_MIN;

    [ForceUnroll]
    for (int iSampleIndex = 0; iSampleIndex < iSampleCount; iSampleIndex++) {
        int2 iPxSamplePos = ClampLoad(iPxPos, iSampleOffsets[iSampleIndex], int2(RenderSize()));
        fSamples[iSampleIndex]        = LoadCurrentLuma(uint2(iPxSamplePos)) * Exposure();

        fLumaMin = min(fLumaMin, fSamples[iSampleIndex]);
        fLumaMax = max(fLumaMax, fSamples[iSampleIndex]);
    }

    float fThreshold = 0.9f;
    float fDissimilarLumaMin = FSR3UPSCALER_FP32_MAX;
    float fDissimilarLumaMax = 0;

    uint uPatternMask = (1u << uint(iNucleusIndex)); // Flag nucleus as similar

    static const int uNumRejectionMasks = 4;
    uint uRejectionMasks[uNumRejectionMasks] = {
        (1u << uint(1)) | (1u << uint(2)) | (1u << uint(4)) | (1u << uint(iNucleusIndex)), // Upper left
        (1u << uint(2)) | (1u << uint(3)) | (1u << uint(5)) | (1u << uint(iNucleusIndex)), // Upper right
        (1u << uint(4)) | (1u << uint(6)) | (1u << uint(7)) | (1u << uint(iNucleusIndex)), // Lower left
        (1u << uint(5)) | (1u << uint(7)) | (1u << uint(8)) | (1u << uint(iNucleusIndex))  // Lower right
    };

    [ForceUnroll]
    for (int iSampleIndex = 1; iSampleIndex < iSampleCount; iSampleIndex++) {

        float fDifference = abs(fSamples[iSampleIndex] - fSamples[iNucleusIndex]) / (fLumaMax - fLumaMin);

        if (fDifference < fThreshold)
        {
            uPatternMask |= (1u << uint(iSampleIndex));
        }
        else
        {
            fDissimilarLumaMin = min(fDissimilarLumaMin, fSamples[iSampleIndex]);
            fDissimilarLumaMax = max(fDissimilarLumaMax, fSamples[iSampleIndex]);
        }
    }

    bool bIsRidge = fSamples[iNucleusIndex] > fDissimilarLumaMax || fSamples[iNucleusIndex] < fDissimilarLumaMin;

    if (!bIsRidge)
    {
        return 0.0f;
    }

    [ForceUnroll]
    for (int i = 0; i < uNumRejectionMasks; i++)
    {
        if ((uPatternMask & uRejectionMasks[i]) == uRejectionMasks[i])
        {
            return 0.0f;
        }
    }

    return 1.0f - fLumaMin / fLumaMax;
}

float UpdateAccumulation(int2 iPxPos, float2 fUv, float2 fMotionVector, float fDisocclusion, float fShadingChange)
{
    float2 fReprojectedUv = fUv + fMotionVector;
    float fAccumulation = 0.0f;

    if (IsUvInside(fReprojectedUv)) {
        float2 fReprojectedUv_HW = ClampUv(fReprojectedUv, PreviousFrameRenderSize(), MaxRenderSize());
        fAccumulation                        = ffxSaturate(SampleAccumulation(fReprojectedUv_HW));
    }
    float fAccumulationAddedPerFrame = AccumulationAddedPerFrame(); //default is 0.333

    // Assume at frame N+0 fShadingChange is 1.0, and all subsequent frames fShadingChange is 0.0 and fDisocclusion is 0.0. Then,
    // frame N+0 fAccumulation will be 0.000
    // frame N+2 fAccumulation will be 0.000 + 0.333 * 1 == 0.333
    // frame N+3 fAccumulation will be 0.000 + 0.333 * 2 == 0.666
    // frame N+4 fAccumulation will be 0.000 + 0.333 * 3 == 0.999
    fAccumulation = lerp(fAccumulation, 0.0f, fShadingChange);

    float fMinDisocclusionAccumulation = MinDisocclusionAccumulation(); //default is -0.333
    // Assume at frame N+0 fDisocclusion is 1.0, and all subsequent frames fShadingChange is 0.0 and fDisocclusion is 0.0. Then,
    // frame N+0 fAccumulation will be -0.333f (but normalized to store in unorm)
    // frame N+1 fAccumulation will be -0.333f + 0.333 * 1 == 0.000
    // frame N+2 fAccumulation will be -0.333f + 0.333 * 2 == 0.333
    // frame N+3 fAccumulation will be -0.333f + 0.333 * 3 == 0.666
    // frame N+4 fAccumulation will be -0.333f + 0.333 * 4 == 0.999
    fAccumulation = lerp(fAccumulation, min(fMinDisocclusionAccumulation, fAccumulation), fDisocclusion);

    fAccumulation *= float(round(fAccumulation * 100.0f) > 1.0f);

    // Update for next frame, normalize to store in unorm
    float fAccumulatedFramesToStore = ffxSaturate(fAccumulation + fAccumulationAddedPerFrame);
    StoreAccumulation(uint2(iPxPos), fAccumulatedFramesToStore);

    return fAccumulation;
}

float ComputeShadingChange(float2 fUv)
{
    // NOTE: Here we re-apply jitter, will be reverted again when sampled in accumulation pass
    float2 fShadingChangeUv = ClampUv(fUv - Jitter() / float2(RenderSize()), ShadingChangeRenderSize(), ShadingChangeMaxRenderSize());
    float fShadingChange = ffxSaturate(SampleShadingChange(fShadingChangeUv));

    return fShadingChange;
}

void PrepareReactivity(int2 iPxPos)
{
    float2 fUv = (float2(iPxPos) + 0.5f) / float2(RenderSize());
    float2 fMotionVector = LoadDilatedMotionVector(uint2(iPxPos));

    // Discard small mvs
    float f4KVelocity = Get4KVelocity(fMotionVector);

    float2 fDilatedUv = fUv + fMotionVector;
    float fDilatedDepth = LoadDilatedDepth(uint2(iPxPos));
    float fDepthInMeters = GetViewSpaceDepthInMeters(fDilatedDepth);

    float fDisocclusion = ComputeDisocclusions(fUv, fMotionVector, GetViewSpaceDepth(fDilatedDepth));
    float fShadingChange = max(DilateReactiveMasks(iPxPos, fUv), ComputeShadingChange(fUv));

    float fMotionDivergence = ComputeMotionDivergence(fUv, fMotionVector, fDilatedDepth);
    float fDilatedTransparencyAndComposition = DilateTransparencyAndCompositionMasks(iPxPos, fUv);
    float fFinalReactiveness = max(fMotionDivergence, fDilatedTransparencyAndComposition);

    float fAccumulation = UpdateAccumulation(iPxPos, fUv, fMotionVector, fDisocclusion, fShadingChange);

    float4 fOutput = {};
    fOutput[REACTIVE]       = fFinalReactiveness;
    fOutput[DISOCCLUSION]   = fDisocclusion;
    fOutput[SHADING_CHANGE] = fShadingChange;
    fOutput[ACCUMULATION]    = fAccumulation;

    StoreDilatedReactiveMasks(uint2(iPxPos), fOutput);

    float fLockStrength = ComputeThinFeatureConfidence(iPxPos);
    if (fLockStrength > (1.0f / 100.0f))
    {
        StoreNewLocks(uint2(ComputeHrPosFromLrPos(int2(iPxPos))), fLockStrength);
    }
}
