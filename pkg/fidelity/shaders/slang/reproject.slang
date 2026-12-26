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

float4 WrapHistory(int2 iPxSample)
{
    return float4(LoadHistory(uint2(iPxSample)));
}

// Expanded upstream DeclareCustomFetchBicubicSamples macro.
FetchedBicubicSamples FetchHistorySamples(int2 iPxSample, int2 iTextureSize)
{
    FetchedBicubicSamples Samples = {};
    Samples.fColor00 = WrapHistory(ClampCoord(iPxSample, int2(-1, -1), iTextureSize));
    Samples.fColor10 = WrapHistory(ClampCoord(iPxSample, int2(0, -1), iTextureSize));
    Samples.fColor20 = WrapHistory(ClampCoord(iPxSample, int2(1, -1), iTextureSize));
    Samples.fColor30 = WrapHistory(ClampCoord(iPxSample, int2(2, -1), iTextureSize));
    Samples.fColor01 = WrapHistory(ClampCoord(iPxSample, int2(-1, 0), iTextureSize));
    Samples.fColor11 = WrapHistory(ClampCoord(iPxSample, int2(0, 0), iTextureSize));
    Samples.fColor21 = WrapHistory(ClampCoord(iPxSample, int2(1, 0), iTextureSize));
    Samples.fColor31 = WrapHistory(ClampCoord(iPxSample, int2(2, 0), iTextureSize));
    Samples.fColor02 = WrapHistory(ClampCoord(iPxSample, int2(-1, 1), iTextureSize));
    Samples.fColor12 = WrapHistory(ClampCoord(iPxSample, int2(0, 1), iTextureSize));
    Samples.fColor22 = WrapHistory(ClampCoord(iPxSample, int2(1, 1), iTextureSize));
    Samples.fColor32 = WrapHistory(ClampCoord(iPxSample, int2(2, 1), iTextureSize));
    Samples.fColor03 = WrapHistory(ClampCoord(iPxSample, int2(-1, 2), iTextureSize));
    Samples.fColor13 = WrapHistory(ClampCoord(iPxSample, int2(0, 2), iTextureSize));
    Samples.fColor23 = WrapHistory(ClampCoord(iPxSample, int2(1, 2), iTextureSize));
    Samples.fColor33 = WrapHistory(ClampCoord(iPxSample, int2(2, 2), iTextureSize));
    return Samples;
}
float4 HistorySample(float2 fUvSample, int2 iTextureSize)
{
    let fPxSample = clamp(fUvSample * float2(iTextureSize) - 0.5f,
        float2(0), float2(iTextureSize - 1));
    float2 fPxFrac = float2(frac(fPxSample));
    let iPxSample = int2(floor(fPxSample));
    return float4(Lanczos2(FetchHistorySamples(iPxSample, iTextureSize), fPxFrac));
}

float2 GetMotionVector(int2 iPxHrPos, float2 fHrUv)
{
#if LOW_RESOLUTION_MOTION_VECTORS
    float2 fDilatedMotionVector = LoadDilatedMotionVector(uint2(int2(fHrUv * float2(RenderSize()))));
#else
    float2 fDilatedMotionVector = LoadInputMotionVector(uint2(iPxHrPos));
#endif

    return fDilatedMotionVector;
}

void ComputeReprojectedUVs(inout AccumulationPassCommonParams params)
{
    params.fReprojectedHrUv = params.fHrUv + params.fMotionVector;

    params.bIsExistingSample = IsUvInside(params.fReprojectedHrUv);
}

void ReprojectHistoryColor(AccumulationPassCommonParams params, inout AccumulationPassData data)
{
    float4 fReprojectedHistory = HistorySample(params.fReprojectedHrUv, PreviousFrameUpscaleSize());

    data.fHistoryColor = fReprojectedHistory.rgb;
    data.fHistoryColor *= DeltaPreExposure();
    data.fHistoryColor *= Exposure();

    data.fHistoryColor = RGBToYCoCg(data.fHistoryColor);

    data.fLock = fReprojectedHistory.w;
}
