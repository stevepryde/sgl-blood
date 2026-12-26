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

struct LumaInstabilityFactorData
{
    float4 fLumaHistory;
    float fLumaInstabilityFactor;
};

LumaInstabilityFactorData ComputeLumaInstabilityFactor(LumaInstabilityFactorData data_, float fCurrentFrameLuma)
{
    LumaInstabilityFactorData data = data_;
    static const int N_MINUS_1 = 0;
    static const int N_MINUS_2 = 1;
    static const int N_MINUS_3 = 2;
    static const int N_MINUS_4 = 3;

    float fLumaInstability = 0.0f;
    float fDiffs0 = (fCurrentFrameLuma - data.fLumaHistory[N_MINUS_1]);
    float fSimilarity0 = MinDividedByMax(fCurrentFrameLuma, data.fLumaHistory[N_MINUS_1], 1.0f);

    float fMaxSimilarity = fSimilarity0;

    if (fSimilarity0 < 1.0f) {
        [ForceUnroll]
        for (int i = N_MINUS_2; i <= N_MINUS_4; i++) {
            float fDiffs1 = (fCurrentFrameLuma - data.fLumaHistory[i]);
            float fSimilarity1 = MinDividedByMax(fCurrentFrameLuma, data.fLumaHistory[i]);

            if (sign(fDiffs0) == sign(fDiffs1)) {

                fMaxSimilarity = max(fMaxSimilarity, fSimilarity1);
            }
        }

        fLumaInstability = float(fMaxSimilarity > fSimilarity0);
    }

    // Shift history
    data.fLumaHistory[N_MINUS_4] = data.fLumaHistory[N_MINUS_3];
    data.fLumaHistory[N_MINUS_3] = data.fLumaHistory[N_MINUS_2];
    data.fLumaHistory[N_MINUS_2] = data.fLumaHistory[N_MINUS_1];
    data.fLumaHistory[N_MINUS_1] = fCurrentFrameLuma;

    data.fLumaHistory /= Exposure();

    data.fLumaInstabilityFactor = fLumaInstability * float(data.fLumaHistory[N_MINUS_4] != 0);

    return data;
}

void LumaInstability(int2 iPxPos)
{
    LumaInstabilityFactorData data = {};
    data.fLumaInstabilityFactor = 0.0f;
    data.fLumaHistory = float4(0.0f, 0.0f, 0.0f, 0.0f);

    float2 fDilatedMotionVector = LoadDilatedMotionVector(uint2(iPxPos));
    float2 fUv = (float2(iPxPos) + 0.5f) / float2(RenderSize());
    float2 fUvCurrFrameJittered = fUv + Jitter() / float2(RenderSize());
    // SDK-P42: the stored history already undid its frame's jitter.
    let fReprojectedUv = fUv + fDilatedMotionVector;

    if (IsUvInside(fReprojectedUv))
    {
        float2 fUvReactive_HW = ClampUv(fUvCurrFrameJittered, RenderSize(), MaxRenderSize());

        float4 fDilatedReactiveMasks = SampleDilatedReactiveMasks(fUvReactive_HW);
        float fReactiveMask = ffxSaturate(fDilatedReactiveMasks[REACTIVE]);
        float fDisocclusion = ffxSaturate(fDilatedReactiveMasks[DISOCCLUSION]);
        float fShadingChange = ffxSaturate(fDilatedReactiveMasks[SHADING_CHANGE]);
        float fAccumulation = ffxSaturate(fDilatedReactiveMasks[ACCUMULATION]);

        bool bAccumulationFactor = fAccumulation > 0.9f;

        bool bComputeInstability = bAccumulationFactor;

        if (bComputeInstability) {

            float2 fUv_HW = ClampUv(fUvCurrFrameJittered, RenderSize(), MaxRenderSize());
            float fCurrentFrameLuma = SampleCurrentLuma(fUv_HW) * Exposure();

            float2 fReprojectedUv_HW = ClampUv(fReprojectedUv, PreviousFrameRenderSize(), MaxRenderSize());
            data.fLumaHistory                    = SampleLumaHistory(fReprojectedUv_HW) * DeltaPreExposure() * Exposure();

            data = ComputeLumaInstabilityFactor(data, fCurrentFrameLuma);

            float fVelocityWeight = 1.0f - ffxSaturate(Get4KVelocity(fDilatedMotionVector) / 20.0f);
            data.fLumaInstabilityFactor *= fVelocityWeight * (1.0f - fDisocclusion) * (1.0f - fReactiveMask) * (1.0f - fShadingChange);
        }
    }

    StoreLumaHistory(uint2(iPxPos), data.fLumaHistory);
    StoreLumaInstability(uint2(iPxPos), data.fLumaInstabilityFactor);
}
