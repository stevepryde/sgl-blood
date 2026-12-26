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

static const int s_MipLevelsToUse = 3;

struct ShadingChangeLumaInfo
{
    float fSamples[s_MipLevelsToUse];
};

ShadingChangeLumaInfo ComputeShadingChangeLuma(int2 iPxPos, float2 fUv, int2 iCurrentSize)
{
    ShadingChangeLumaInfo info = {};

    float2 fMipUv = ClampUv(fUv, ShadingChangeRenderSize(), GetSPDMipDimensions(0));

    [ForceUnroll]
    for (int iMipLevel = iShadingChangeMipStart; iMipLevel < s_MipLevelsToUse; iMipLevel++) {

        float2 fSample = SampleSPDMipLevel(fMipUv, uint(iMipLevel));

        info.fSamples[iMipLevel] = abs(fSample.x * fSample.y);
    }

    return info;
}

void ShadingChange(int2 iPxPos)
{
    if (IsOnScreen(int2(iPxPos), ShadingChangeRenderSize())) {

        float2 fUv = (float2(iPxPos) + 0.5f) / float2(ShadingChangeRenderSize());
        float2 fUvJittered = fUv + Jitter() / float2(RenderSize());

        ShadingChangeLumaInfo info = ComputeShadingChangeLuma(iPxPos, fUvJittered, ShadingChangeRenderSize());

        float fScale = 1.0f + float(iShadingChangeMipStart / s_MipLevelsToUse);
        float fShadingChange = 0.0f;

        [ForceUnroll]
        for (int iMipLevel = iShadingChangeMipStart; iMipLevel < s_MipLevelsToUse; iMipLevel++)
        {
            if (info.fSamples[iMipLevel] > 0) {
                fShadingChange = max(fShadingChange, info.fSamples[iMipLevel]) * fScale;
            }
        }

        StoreShadingChange(uint2(iPxPos), ffxSaturate(fShadingChange));
    }
}
