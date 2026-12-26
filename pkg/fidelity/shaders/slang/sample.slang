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

struct FetchedBicubicSamples {

    float4 fColor00;
    float4 fColor10;
    float4 fColor20;
    float4 fColor30;

    float4 fColor01;
    float4 fColor11;
    float4 fColor21;
    float4 fColor31;

    float4 fColor02;
    float4 fColor12;
    float4 fColor22;
    float4 fColor32;

    float4 fColor03;
    float4 fColor13;
    float4 fColor23;
    float4 fColor33;
};

// FSR1 lanczos approximation. Input is x*x and must be <= 4.
float Lanczos2ApproxSqNoClamp(float x2)
{
    float a = (2.0f / 5.0f) * x2 - 1;
    float b = (1.0f / 4.0f) * x2 - 1;
    return ((25.0f / 16.0f) * a * a - (25.0f / 16.0f - 1)) * (b * b);
}

float Lanczos2ApproxSq(float x2_)
{
    float x2 = x2_;
    x2 = ffxMin(x2, 4.0f);
    return Lanczos2ApproxSqNoClamp(x2);
}

// SDK-P44: reflection restricts the angle to [0, pi/4]. Evaluate the
// degree 9 and 8 Taylor series over the full interval to avoid depending
// on device sin/cos accuracy near zero or at the reflection boundary.
float2 HistorySinCos(float angle)
{
    let a2 = angle * angle;
    let s = angle * (1.0f + a2 * (-1.0f / 6.0f + a2 * (1.0f / 120.0f + a2 * (-1.0f / 5040.0f + a2 * (1.0f / 362880.0f)))));
    let c = 1.0f + a2 * (-0.5f + a2 * (1.0f / 24.0f + a2 * (-1.0f / 720.0f + a2 * (1.0f / 40320.0f))));
    return float2(s, c);
}

float4 ReferenceWeights(float fraction)
{
    let t = min(fraction, 1.0f - fraction);
    const float HALF_PI = 1.5707963267948966;
    let sc = HistorySinCos(HALF_PI * t);
    let s = sc.x;
    let c = sc.y;
    let d = float4(1.0f + t, t, 1.0f - t, 2.0f - t);
    let factor = (1.0 / (HALF_PI * HALF_PI)) * s * c;
    var w = float4(-c, s, c, -s) * factor / max(d * d, float4(FSR3UPSCALER_FP32_MIN));
    w.y = t < FSR3UPSCALER_EPSILON ? 1.0f : w.y;
    return fraction > 0.5f ? w.wzyx : w;
}

float4 HistoryWeights(float t)
{
    return ReferenceWeights(t);
}

float4 NormalizedHistoryWeights(float t)
{
    let w = HistoryWeights(t);
    let sum = w.x + w.y + w.z + w.w;
    if (sum <= 0.0f) {
        return t > 0.5f ? float4(0, 0, 1, 0) : float4(0, 1, 0, 0);
    }
    return w / sum;
}

float4 FilterHistoryRow(float4 a, float4 b, float4 c, float4 d, float4 w)
{
    return w.x * float4(a) + w.y * float4(b) + w.z * float4(c) + w.w * float4(d);
}

float4 Lanczos2(FetchedBicubicSamples Samples, float2 fPxFrac)
{
    let x = NormalizedHistoryWeights(fPxFrac.x);
    let y = NormalizedHistoryWeights(fPxFrac.y);
    let row0 = FilterHistoryRow(Samples.fColor00, Samples.fColor10, Samples.fColor20, Samples.fColor30, x);
    let row1 = FilterHistoryRow(Samples.fColor01, Samples.fColor11, Samples.fColor21, Samples.fColor31, x);
    let row2 = FilterHistoryRow(Samples.fColor02, Samples.fColor12, Samples.fColor22, Samples.fColor32, x);
    let row3 = FilterHistoryRow(Samples.fColor03, Samples.fColor13, Samples.fColor23, Samples.fColor33, x);
    let color = y.x * row0 + y.y * row1 + y.z * row2 + y.w * row3;

    // Dering against the central 2x2 footprint.
    let lo = min(min(Samples.fColor11, Samples.fColor21), min(Samples.fColor12, Samples.fColor22));
    let hi = max(max(Samples.fColor11, Samples.fColor21), max(Samples.fColor12, Samples.fColor22));
    return clamp(color, float4(lo), float4(hi));
}

// SDK-P41: the outermost texels are valid history, even for a 1x1 viewport.
int2 ClampCoord(int2 iPxSample, int2 iPxOffset, int2 iTextureSize)
{
    int2 result = iPxSample + iPxOffset;
    result.x = max(int(0), min(result.x, iTextureSize.x - int(1)));
    result.y = max(int(0), min(result.y, iTextureSize.y - int(1)));
    return result;
}
