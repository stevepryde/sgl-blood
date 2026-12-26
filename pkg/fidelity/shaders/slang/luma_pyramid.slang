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

static const int LOG_LUMA = 0;
static const int LUMA = 1;
static const int DEPTH_IN_METERS = 2;

float4 SpdLoadSourceImage(int2 iPxPos_, uint slice)
{
    let iPxPos = float2(iPxPos_);
    //We assume linear data. if non-linear input (sRGB, ...),
    //then we should convert to linear first and back to sRGB on output.
    int2 iPxSamplePos = ClampLoad(int2(iPxPos), int2(0, 0), int2(RenderSize()));

    float fLuma = LoadCurrentLuma(uint2(iPxSamplePos));
    float fLogLuma = max(FSR3UPSCALER_EPSILON, log(fLuma));
    float fFarthestDepthInMeters = LoadFarthestDepth(uint2(iPxSamplePos));

    float4 fOutput = float4(0.0f, 0.0f, 0.0f, 0.0f);
    fOutput[LOG_LUMA]           = fLogLuma;
    fOutput[LUMA]               = fLuma;
    fOutput[DEPTH_IN_METERS]    = fFarthestDepthInMeters;

    return fOutput;
}

float4 SpdLoad(int2 tex, uint slice)
{
    // WGSL does not fold resource switches across calls as DXC does. This
    // pass only accesses mip 5; keep its reachable bindings equal to the SDK.
#if SPD_PHASE == 1
    // A split SPD loads mip 5 in its second dispatch only.
    return float4(0);
#else
    uint width, height;
    rw_spd_mip5.GetDimensions(width, height);
    if (ffxOutside(tex, uint2(width, height))) {
        return float4(0);
    }
    return float4(rw_spd_mip5[tex].xy, 0, 0);
#endif
}

float4 SpdReduce4(float4 v0, float4 v1, float4 v2, float4 v3)
{
    return (v0 + v1 + v2 + v3) * 0.25f;
}

void SpdStore(int2 pix, float4 outValue, uint index_, uint slice)
{
    uint index = index_;
    if (index == 5)
    {
#if SPD_PHASE != 2
        // A split SPD stores mip 5 in its first dispatch only.
        if (!ffxOutside(pix, textureDimensions(rw_spd_mip5))) {
            rw_spd_mip5.Store(pix, float4(outValue.xy, 0, 0));
        }
#endif
    }
    else if (index == 0) {
        StoreFarthestDepthMip1(uint2(pix), outValue[DEPTH_IN_METERS]);
    }

    if (index == MipCount() - 1) { //accumulate on 1x1 level

        if (all(pix == int2(0, 0)))
        {
            float4 frameInfo = LoadFrameInfo();
            float fSceneAvgLuma = outValue[LUMA];
            float fPrevLogLuma = frameInfo[FRAME_INFO_LOG_LUMA];
            float fLogLuma = outValue[LOG_LUMA];

            if (fPrevLogLuma < resetAutoExposureAverageSmoothing) // Compare Lavg, so small or negative values
            {
                fLogLuma = fPrevLogLuma + (fLogLuma - fPrevLogLuma) * (1.0f - exp(-DeltaTime()));
                fLogLuma = max(0.0f, fLogLuma);
            }

            frameInfo[FRAME_INFO_EXPOSURE]             = ComputeAutoExposureFromLavg(fLogLuma);
            frameInfo[FRAME_INFO_LOG_LUMA]             = fLogLuma;
            frameInfo[FRAME_INFO_SCENE_AVERAGE_LUMA]   = fSceneAvgLuma;

            StoreFrameInfo(frameInfo);
        }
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

void ComputeAutoExposure(uint3 WorkGroupId, uint LocalThreadIndex)
{
    SpdDownsample(
        uint2(WorkGroupId.xy),
        uint(LocalThreadIndex),
        uint(MipCount()),
        uint(NumWorkGroups()),
        uint(WorkGroupId.z),
        uint2(WorkGroupOffset()));
}
