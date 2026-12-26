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

void Accumulate(AccumulationPassCommonParams params, inout AccumulationPassData data)
{
    // Avoid invalid values when accumulation and upsampled weight is 0
    data.fHistoryWeight *= float(data.fHistoryWeight > FSR3UPSCALER_FP16_MIN);
    data.fHistoryWeight = max(FSR3UPSCALER_EPSILON, data.fHistoryWeight + data.fUpsampledWeight);

#if HDR_COLOR_INPUT
    //YCoCg -> RGB -> Tonemap_f32x3 -> YCoCg (Use RGB tonemapper to avoid color desaturation)
    data.fUpsampledColor    = RGBToYCoCg(Tonemap(YCoCgToRGB(data.fUpsampledColor)));
    data.fHistoryColor      = RGBToYCoCg(Tonemap(YCoCgToRGB(data.fHistoryColor)));
#endif

    float fAlpha = ffxSaturate(data.fUpsampledWeight / data.fHistoryWeight);
    data.fHistoryColor      = lerp(data.fHistoryColor, data.fUpsampledColor, fAlpha);
    data.fHistoryColor      = YCoCgToRGB(data.fHistoryColor);

#if HDR_COLOR_INPUT
    data.fHistoryColor      = InverseTonemap(data.fHistoryColor);
#endif
}

void RectifyHistory(AccumulationPassCommonParams params, inout AccumulationPassData data)
{
    float f4kVelocityFactor = ffxSaturate(params.f4KVelocity / 20.0f);
    float fDistanceFactor = ffxSaturate(0.75f - params.fFarthestDepthInMeters / 20.0f);
    float fAccumulationFactor = 1.0f - params.fAccumulation;
    float fReactiveFactor = pow(params.fReactiveMask, 1.0f / 2.0f);
    float fShadingChangeFactor = params.fShadingChange;
    float fBoxScaleT = max(f4kVelocityFactor, max(fDistanceFactor, max(fAccumulationFactor, max(fReactiveFactor, fShadingChangeFactor))));

    float fBoxScale = lerp(3.0f, 1.0f, fBoxScaleT);
    float3 fScaledBoxVec = data.clippingBox.boxVec * fBoxScale;

    // SDK-P39/P43: apply both boxes even when history is inside one of
    // them. Otherwise a tiny change in one axis can switch RGB clipping
    // on for an unrelated channel. Leave interior history untouched.
    let center = data.clippingBox.boxCenter;
    let clipped = clamp(data.fHistoryColor, center - fScaledBoxVec, center + fScaledBoxVec);
    let clippedRgb = YCoCgToRGB(clipped);
    let clampedRgb = clamp(clippedRgb, data.rgbMin, data.rgbMax);
    if (any(clipped != data.fHistoryColor) || any(clampedRgb != clippedRgb)) {
        let fFinalClampedHistoryColor = RGBToYCoCg(clampedRgb);

        // Scale history color using rectification info, also using accumulation mask to avoid potential invalid color protection
        float fHistoryContribution = max(params.fLumaInstabilityFactor, data.fLockContributionThisFrame) * params.fAccumulation * (1 - params.fDisocclusion);
        // SDK-P40: a thin feature can miss the heavily weighted taps of
        // the variance box, even with full accumulation and no disocclusion.
        // Use the ridge detector's luma contrast across the full footprint
        // and the history share of the Lanczos resolve. A weak current
        // sample should not replace reliable edge history by clipping it
        // before the blend. Flat regions retain the SDK's rejection.
        let confidence = float(!params.bIsNewSample) * data.fHistoryWeight * (1.0 - max(params.fReactiveMask, params.fDisocclusion));
        let current = data.fUpsampledWeight / max(FSR3UPSCALER_EPSILON, data.fUpsampledWeight + data.fHistoryWeight);
        let contrast = 1.0 - MinDividedByMax(data.clippingBox.aabbMin.x, data.clippingBox.aabbMax.x, 1.0);
        let keep = max(fHistoryContribution, confidence * contrast * (1.0 - current));
        data.fHistoryColor = lerp(fFinalClampedHistoryColor, data.fHistoryColor, ffxSaturate(keep));
    }
}

void UpdateLockStatus(AccumulationPassCommonParams params, inout AccumulationPassData data)
{
    data.fLock *= float(params.bIsNewSample == false);

    float fLifetimeDecreaseFactor = max(ffxSaturate(params.fShadingChange), max(params.fReactiveMask, params.fDisocclusion));
    data.fLock = max(0.0f, data.fLock - fLifetimeDecreaseFactor * fLockMax);

    // Compute this frame lock contribution
    data.fLockContributionThisFrame = ffxSaturate(ffxSaturate(data.fLock - fLockThreshold) * (fLockMax - fLockThreshold));

    float fNewLockIntensity = LoadRwNewLocks(uint2(params.iPxHrPos)) * (1.0f - max(params.fShadingChange * 0, params.fReactiveMask));
    data.fLock = max(0.0f, min(data.fLock + fNewLockIntensity, fLockMax));

    // Preparing for next frame
    float fLifetimeDecrease = (0.1f / JitterSequenceLength()) * (1.0f - fLifetimeDecreaseFactor);
    data.fLock = max(0.0f, data.fLock - fLifetimeDecrease);

    // we expect similar motion for next frame
    // kill lock if that location is outside screen, avoid locks to be clamped to screen borders
    float2 fEstimatedUvNextFrame = params.fHrUv - params.fMotionVector;
    data.fLock *= float(IsUvInside(fEstimatedUvNextFrame) == true);
}

void ComputeBaseAccumulationWeight(AccumulationPassCommonParams params, inout AccumulationPassData data)
{
    float fBaseAccumulation = params.fAccumulation;

    fBaseAccumulation = min(fBaseAccumulation, lerp(fBaseAccumulation, 0.15f, ffxSaturate(max(0.0f, (params.f4KVelocity * VelocityFactor()) / 0.5f))));

    data.fHistoryWeight = fBaseAccumulation;
}

void InitPassData(int2 iPxHrPos, inout AccumulationPassCommonParams params, inout AccumulationPassData data)
{
    // Init constant params
    params.iPxHrPos                     = iPxHrPos;
    float2 fHrUv = (float2(iPxHrPos) + 0.5f) / float2(UpscaleSize());
    params.fHrUv                        = fHrUv;
    params.fLrUvJittered                = fHrUv + Jitter() / float2(RenderSize());
    params.fLrUv_HwSampler              = ClampUv(params.fLrUvJittered, RenderSize(), MaxRenderSize());

    params.fMotionVector                = GetMotionVector(iPxHrPos, fHrUv);
    params.f4KVelocity                  = Get4KVelocity(params.fMotionVector);

    ComputeReprojectedUVs(params);

    float2 fLumaInstabilityUv_HW = ClampUv(fHrUv, RenderSize(), MaxRenderSize());
    params.fLumaInstabilityFactor       = SampleLumaInstability(fLumaInstabilityUv_HW);

    float2 fFarthestDepthUv = ClampUv(params.fLrUvJittered, RenderSize() / 2, GetFarthestDepthMip1ResourceDimensions());
    params.fFarthestDepthInMeters       = SampleFarthestDepthMip1(fFarthestDepthUv);
    params.bIsNewSample                 = (params.bIsExistingSample == false || 0 == FrameIndex());

    float4 fDilatedReactiveMasks = SampleDilatedReactiveMasks(params.fLrUv_HwSampler);
    params.fReactiveMask                = ffxSaturate(fDilatedReactiveMasks[REACTIVE]);
    params.fDisocclusion                = ffxSaturate(fDilatedReactiveMasks[DISOCCLUSION]);
    params.fShadingChange               = ffxSaturate(fDilatedReactiveMasks[SHADING_CHANGE]);
    params.fAccumulation                = ffxSaturate(fDilatedReactiveMasks[ACCUMULATION]);
    params.fAccumulation *= float(round(params.fAccumulation * 100.0f) > 1.0f);

    // Init variable data
    data.fUpsampledColor                = float3(0.0f, 0.0f, 0.0f);
    data.fHistoryColor                  = float3(0.0f, 0.0f, 0.0f);
    data.fHistoryWeight                 = 1.0f;
    data.fUpsampledWeight               = 0.0f;
    data.fLock                          = 0.0f;
    data.fLockContributionThisFrame     = 0.0f;
}

void Accumulate(int2 iPxHrPos)
{
    AccumulationPassCommonParams params = {};
    AccumulationPassData data = {};
    InitPassData(iPxHrPos, params, data);

    if (params.bIsExistingSample && !params.bIsNewSample) {
        ReprojectHistoryColor(params, data);
    }

    UpdateLockStatus(params, data);

    ComputeBaseAccumulationWeight(params, data);

    ComputeUpsampledColorAndWeight(params, data);

    RectifyHistory(params, data);

    Accumulate(params, data);

    data.fHistoryColor /= Exposure();

    data.fHistoryColor = max(data.fHistoryColor, float3(0.0f, 0.0f, 0.0f));

    StoreInternalColorAndWeight(uint2(iPxHrPos), float4(data.fHistoryColor, data.fLock));

    // Output final color when RCAS is disabled
#if APPLY_SHARPENING == 0
    StoreUpscaledOutput(uint2(iPxHrPos), data.fHistoryColor);
#endif
    StoreNewLocks(uint2(iPxHrPos), 0);
}
