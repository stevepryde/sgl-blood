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

float4 FsrRcasLoadF(int2 p)
{
    float4 color = LoadRCAS_Input(p);
    return float4(color.rgb * Exposure(), color.a);
}

#include "ffx_fsr1.slang"

void CurrFilter(uint2 pos)
{
    float r, g, b;
    FsrRcasF(r, g, b, pos, RCASConfig());
    StoreUpscaledOutput(pos, float3(r, g, b) / Exposure());
}

void RCAS(uint3 LocalThreadId, uint3 WorkGroupId, uint3 Dtid)
{
    // Do remapping of local xy in workgroup for a more PS-like swizzle pattern.
    uint2 gxy = ffxRemapForQuad(LocalThreadId.x) + uint2(WorkGroupId.x << 4u, WorkGroupId.y << 4u);
    CurrFilter(gxy);
    gxy.x += 8u;
    CurrFilter(gxy);
    gxy.y += 8u;
    CurrFilter(gxy);
    gxy.x -= 8u;
    CurrFilter(gxy);
}
