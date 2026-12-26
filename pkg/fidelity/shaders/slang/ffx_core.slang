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

#include "ffx_core_lane_math.slang"
void FFX_GROUP_MEMORY_BARRIER()
{
    GroupMemoryBarrierWithGroupSync();
}

uint ffxAsUInt32(float x)
{
    return asuint(x);
}

float ffxAsFloat(uint x)
{
    return asfloat(x);
}

// rcp(x). WGSL: 1 / x, as DXC emits it (OpFDiv).
float ffxReciprocal(float x)
{
    return 1.0f / x;
}

float ffxSaturate(float x)
{
    return saturate(x);
}

float2 ffxFract(float2 x)
{
    return x - floor(x);
}

float ffxMax3(float x, float y, float z)
{
    return max(x, max(y, z));
}

float ffxMin3(float x, float y, float z)
{
    return min(x, min(y, z));
}

float ffxMin(float x, float y)
{
    return min(x, y);
}

float2 ffxMin(float2 x, float2 y)
{
    return min(x, y);
}

float3 ffxMin(float3 x, float3 y)
{
    return min(x, y);
}

float ffxMax(float x, float y)
{
    return max(x, y);
}

float2 ffxMax(float2 x, float2 y)
{
    return max(x, y);
}

float3 ffxMax(float3 x, float3 y)
{
    return max(x, y);
}

float ffxPow(float x, float y)
{
    return pow(x, y);
}

float ffxApproximateReciprocalMedium(float value)
{
    float b = ffxAsFloat(uint(0x7ef19fff) - ffxAsUInt32(value));
    return b * (-b * value + float(2.0));
}

uint2 ffxRemapForQuad(uint a)
{
    return uint2(ffxBitfieldExtract(a, 1u, 3u), ffxBitfieldInsertMask(ffxBitfieldExtract(a, 3u, 3u), a, 1u));
}

// HLSL Load outside a resource (coordinate or mip) returns zero and a store
// outside it is discarded; WGSL leaves both undefined. SDK accessors test first.

bool ffxOutside(int2 coordinate, uint2 size)
{
    // | evaluates both tests where || could skip the second: naga emits || as a
    // branch, which costs up to 0.04 ms of a pass at 1920x1080 on Apple M5
    // (SDK-P26).
    return any(coordinate < int2(0)) | any(uint2(coordinate) >= size);
}

uint2 textureDimensions(Texture2D<float4> tex)
{
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 textureDimensions(RWTexture2D<float4> tex)
{
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 textureDimensions(WTexture2D<float4> tex)
{
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 textureDimensions(Texture2D<float4> tex, uint mip)
{
    uint w, h, levels;
    tex.GetDimensions(mip, w, h, levels);
    return uint2(w, h);
}
