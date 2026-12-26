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

void Deringing(RectificationBox clippingBox, inout float3 fColor)
{
    fColor = clamp(fColor, clippingBox.aabbMin, clippingBox.aabbMax);
}

float GetUpsampleLanczosWeight(float2 fSrcSampleOffset, float fKernelWeight)
{
    float2 fSrcSampleOffsetBiased = fSrcSampleOffset * float2(fKernelWeight);
    float fSampleWeight = Lanczos2ApproxSq(dot(fSrcSampleOffsetBiased, fSrcSampleOffsetBiased));
    return fSampleWeight;
}

float ComputeMaxKernelWeight(AccumulationPassCommonParams params, inout AccumulationPassData data)
{

    float fKernelSizeBias = 1.0f + (1.0f / float2(DownscaleFactor()) - 1.0f).x;

    return min(float(1.99f), fKernelSizeBias);
}

void ComputeUpsampledColorAndWeight(AccumulationPassCommonParams params, inout AccumulationPassData data)
{
    // We compute a sliced lanczos filter with 2 lobes (other slices are accumulated temporaly)
    float2 fDstOutputPos = float2(params.iPxHrPos) + float2(0.5f);
    float2 fSrcOutputPos = fDstOutputPos * DownscaleFactor();
    int2 iSrcInputPos = int2(floor(fSrcOutputPos));
    float2 fSrcUnjitteredPos = (float2(iSrcInputPos) + float2(0.5f, 0.5f)) - Jitter(); // This is the un-jittered position of the sample at offset 0,0
    float2 fBaseSampleOffset = float2(fSrcUnjitteredPos - fSrcOutputPos);

    int2 offsetTL = {};
    offsetTL.x = fSrcUnjitteredPos.x > fSrcOutputPos.x ? -2 : -1;
    offsetTL.y = fSrcUnjitteredPos.y > fSrcOutputPos.y ? -2 : -1;

    //Load samples
    // If fSrcUnjitteredPos.y > fSrcOutputPos.y, indicates offsetTL.y = -2, sample offset Y will be [-2, 1], clipbox will be rows [1, 3].
    // Flip row# for sampling offset in this case, so first 0~2 rows in the sampled array can always be used for computing the clipbox.
    // This reduces branch or cmove on sampled colors, but moving this overhead to sample position / weight calculation time which apply to less values.
    bool bFlipRow = fSrcUnjitteredPos.y > fSrcOutputPos.y;
    bool bFlipCol = fSrcUnjitteredPos.x > fSrcOutputPos.x;
    float2 fOffsetTL = float2(offsetTL);

    bool bIsInitialSample = (params.fAccumulation == 0.0f);

    float3 fSamples[9];
    int iSampleIndex = 0;

    [ForceUnroll]
    for (int row = 0; row < 3; row++) {
        [ForceUnroll]
        for (int col = 0; col < 3; col++) {
            int2 iSampleColRow = int2(bFlipCol ? 3 - col : col, bFlipRow ? 3 - row : row);
            int2 iSrcSamplePos = int2(iSrcInputPos) + offsetTL + iSampleColRow;
            int2 iSampleCoord = ClampLoad(iSrcSamplePos, int2(0, 0), int2(RenderSize()));

            // Bound rectification by the observed linear channels before
            // the YCoCg transform or initial-frame tonemapping.
            let rgb = max(float3(0), r_input_color_jittered[iSampleCoord].rgb) * Exposure();
            data.rgbMin = iSampleIndex == 0 ? rgb : min(data.rgbMin, rgb);
            data.rgbMax = iSampleIndex == 0 ? rgb : max(data.rgbMax, rgb);
            fSamples[iSampleIndex] = RGBToYCoCg(rgb);

            iSampleIndex++;
        }
    }

#if HDR_COLOR_INPUT
    if (bIsInitialSample)
    {
        [ForceUnroll]
        for (iSampleIndex = 0; iSampleIndex < 9; iSampleIndex++)
        {
            //YCoCg -> RGB -> Tonemap_f32x3 -> YCoCg (Use RGB tonemapper to avoid color desaturation)
            fSamples[iSampleIndex] = RGBToYCoCg(Tonemap(YCoCgToRGB(fSamples[iSampleIndex])));
        }
    }
#endif

    // Identify how much of each upsampled color to be used for this frame
    float fKernelBiasMax = ComputeMaxKernelWeight(params, data);
    float fKernelBiasMin = max(1.0f, ((1.0f + fKernelBiasMax) * 0.3f));

    float fKernelBiasWeight =
        min(1.0f - params.fDisocclusion * 0.5f,
        min(1.0f - params.fShadingChange,
        ffxSaturate(data.fHistoryWeight * 5.0f)
        ));

    float fKernelBias = lerp(fKernelBiasMin, fKernelBiasMax, fKernelBiasWeight);

    iSampleIndex = 0;

    [ForceUnroll]
    for (int row = 0; row < 3; row++)
    {
        [ForceUnroll]
        for (int col = 0; col < 3; col++)
        {
            int2 sampleColRow = int2(bFlipCol ? 3 - col : col, bFlipRow ? 3 - row : row);
            float2 fOffset = fOffsetTL + float2(sampleColRow);
            float2 fSrcSampleOffset = fBaseSampleOffset + fOffset;

            int2 iSrcSamplePos = int2(iSrcInputPos) + int2(offsetTL) + sampleColRow;
            float fOnScreenFactor = float(IsOnScreen(int2(iSrcSamplePos), int2(RenderSize())));

            if (!bIsInitialSample)
            {
                float fSampleWeight = fOnScreenFactor * float(GetUpsampleLanczosWeight(fSrcSampleOffset, fKernelBias));

                data.fUpsampledColor += fSamples[iSampleIndex] * fSampleWeight;
                data.fUpsampledWeight += fSampleWeight;
            }

            // Update rectification box
            {
                float fRectificationCurveBias = -2.3f;
                float fSrcSampleOffsetSq = dot(fSrcSampleOffset, fSrcSampleOffset);
                float fBoxSampleWeight = exp(fRectificationCurveBias * fSrcSampleOffsetSq) * fOnScreenFactor;

                bool bInitialSample = (row == 0) && (col == 0);
                RectificationBoxAddSample(bInitialSample, data.clippingBox, fSamples[iSampleIndex], fBoxSampleWeight);
            }
            iSampleIndex++;
        }
    }

    RectificationBoxComputeVarianceBoxData(data.clippingBox);

    data.fUpsampledWeight *= float(data.fUpsampledWeight > FSR3UPSCALER_EPSILON);

    if (data.fUpsampledWeight > FSR3UPSCALER_EPSILON) {
        // Normalize for deringing (we need to compare colors)
        data.fUpsampledColor = data.fUpsampledColor / data.fUpsampledWeight;
        data.fUpsampledWeight *= fAverageLanczosWeightPerFrame;

        // Metal stores vec3 structure fields packed; pass a function-local
        // vector so the translated inout reference has its required alignment.
        float3 fDeringedColor = data.fUpsampledColor;
        Deringing(data.clippingBox, fDeringedColor);
        data.fUpsampledColor = fDeringedColor;
    }

    // Initial samples using tonemapped upsampling
    if (bIsInitialSample) {
#if HDR_COLOR_INPUT
        data.fUpsampledColor  = RGBToYCoCg(InverseTonemap(YCoCgToRGB(data.clippingBox.boxCenter)));
#else
        data.fUpsampledColor  = data.clippingBox.boxCenter;
#endif
        data.fUpsampledWeight = 1.0f;
        data.fHistoryWeight   = 0.0f;
    }
}
