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

struct FfxDebugViewport
{
    int2 offset;
    int2 size;
};

// Macro to cull and draw debug viewport

float2 getTransformedUv(int2 iPxPos, FfxDebugViewport vp)
{
    float2 fUv = (float2(iPxPos - vp.offset) + 0.5f) / float2(vp.size);

    return fUv;
}

float3 getMotionVectorColor(float2 fMotionVector)
{
    return float3(0.5f + fMotionVector * float2(RenderSize()) * 0.5f, 0.5f);
}

void drawDilatedMotionVectors(int2 iPxPos, FfxDebugViewport vp)
{
    float2 fUv = getTransformedUv(iPxPos, vp);

    float2 fUv_HW = ClampUv(fUv, RenderSize(), MaxRenderSize());

    float2 fMotionVector = SampleDilatedMotionVector(fUv_HW);

    StoreUpscaledOutput(uint2(iPxPos), getMotionVectorColor(fMotionVector));
}

void drawDisocclusionMask(int2 iPxPos, FfxDebugViewport vp)
{
    float2 fUv = getTransformedUv(iPxPos, vp);

    float2 fUv_HW = ClampUv(fUv, RenderSize(), MaxRenderSize());

    float fDisocclusionFactor = ffxSaturate(SampleDilatedReactiveMasks(fUv_HW)[DISOCCLUSION]);

    StoreUpscaledOutput(uint2(iPxPos), float3(0, fDisocclusionFactor, 0));
}

void drawDetailProtectionTakedown(int2 iPxPos, FfxDebugViewport vp)
{
    float2 fUv = getTransformedUv(iPxPos, vp);

    float2 fUv_HW = ClampUv(fUv, RenderSize(), MaxRenderSize());

    float fProtectionTakedown = ffxSaturate(SampleDilatedReactiveMasks(fUv_HW)[REACTIVE]);

    StoreUpscaledOutput(uint2(iPxPos), float3(0, fProtectionTakedown, 0));
}

void drawReactiveness(int2 iPxPos, FfxDebugViewport vp)
{
    float2 fUv = getTransformedUv(iPxPos, vp);

    float2 fUv_HW = ClampUv(fUv, RenderSize(), MaxRenderSize());

    float fShadingChange = ffxSaturate(SampleDilatedReactiveMasks(fUv_HW)[SHADING_CHANGE]);

    StoreUpscaledOutput(uint2(iPxPos), float3(0, fShadingChange, 0));
}

void drawProtectedAreas(int2 iPxPos, FfxDebugViewport vp)
{
    float2 fUv = getTransformedUv(iPxPos, vp);

    float fProtection = ffxSaturate(SampleHistory(fUv).w - fLockThreshold);

    StoreUpscaledOutput(uint2(iPxPos), float3(fProtection, 0, 0));
}

void drawDilatedDepthInMeters(int2 iPxPos, FfxDebugViewport vp)
{
    float2 fUv = getTransformedUv(iPxPos, vp);

    float2 fUv_HW = ClampUv(fUv, RenderSize(), MaxRenderSize());

    float fDilatedDepth = SampleDilatedDepth(fUv_HW);
    float fDepthInMeters = GetViewSpaceDepthInMeters(fDilatedDepth);

    StoreUpscaledOutput(uint2(iPxPos), float3(ffxSaturate(fDepthInMeters / 25.0f), 0, 0));
}

bool pointIsInsideViewport(int2 iPxPos, FfxDebugViewport vp)
{
    int2 extent = vp.offset + vp.size;

    return (iPxPos.x >= vp.offset.x && iPxPos.x < extent.x) && (iPxPos.y >= vp.offset.y && iPxPos.y < extent.y);
}

void DebugView(int2 iPxPos)
{
#define VIEWPORT_GRID_SIZE_X 3
#define VIEWPORT_GRID_SIZE_Y 3

    float2 fViewportScale = float2(1.0f / VIEWPORT_GRID_SIZE_X, 1.0f / VIEWPORT_GRID_SIZE_Y);
    int2 iViewportSize = int2(float2(UpscaleSize()) * fViewportScale);

    // compute grid [y][x] for easier placement of viewports
    FfxDebugViewport vp[VIEWPORT_GRID_SIZE_Y][VIEWPORT_GRID_SIZE_X];
    for (int y = 0; y < VIEWPORT_GRID_SIZE_Y; y++)
    {
        for (int x = 0; x < VIEWPORT_GRID_SIZE_X; x++)
        {
            vp[y][x].offset = iViewportSize * int2(x, y);
            vp[y][x].size   = iViewportSize;
        }
    }

    // top row
    if (pointIsInsideViewport(iPxPos, vp[0][0])) { drawDilatedMotionVectors(iPxPos, vp[0][0]); };
    if (pointIsInsideViewport(iPxPos, vp[0][1])) { drawProtectedAreas(iPxPos, vp[0][1]); };
    if (pointIsInsideViewport(iPxPos, vp[0][2])) { drawDilatedDepthInMeters(iPxPos, vp[0][2]); };

    // bottom row
    if (pointIsInsideViewport(iPxPos, vp[2][0])) { drawDisocclusionMask(iPxPos, vp[2][0]); };
    if (pointIsInsideViewport(iPxPos, vp[2][1])) { drawReactiveness(iPxPos, vp[2][1]); };
    if (pointIsInsideViewport(iPxPos, vp[2][2])) { drawDetailProtectionTakedown(iPxPos, vp[2][2]); };
}
