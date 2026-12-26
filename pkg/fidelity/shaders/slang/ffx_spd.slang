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

// The host dispatch boundary replaces the SDK's last-workgroup election.
static const uint spdPhase = SPD_PHASE;

void ffxSpdWorkgroupShuffleBarrier()
{
    FFX_GROUP_MEMORY_BARRIER();
}

float4 SpdReduceIntermediate(uint2 i0, uint2 i1, uint2 i2, uint2 i3)
{
    float4 v0 = SpdLoadIntermediate(i0.x, i0.y);
    float4 v1 = SpdLoadIntermediate(i1.x, i1.y);
    float4 v2 = SpdLoadIntermediate(i2.x, i2.y);
    float4 v3 = SpdLoadIntermediate(i3.x, i3.y);
    return SpdReduce4(v0, v1, v2, v3);
}

float4 SpdReduceLoad4(uint2 i0, uint2 i1, uint2 i2, uint2 i3, uint slice)
{
    float4 v0 = SpdLoad(int2(i0), slice);
    float4 v1 = SpdLoad(int2(i1), slice);
    float4 v2 = SpdLoad(int2(i2), slice);
    float4 v3 = SpdLoad(int2(i3), slice);
    return SpdReduce4(v0, v1, v2, v3);
}

float4 SpdReduceLoad4(uint2 base, uint slice)
{
    return SpdReduceLoad4(uint2(base + uint2(0u, 0u)), uint2(base + uint2(0u, 1u)), uint2(base + uint2(1u, 0u)), uint2(base + uint2(1u, 1u)), slice);
}

float4 SpdReduceLoadSourceImage4(uint2 i0, uint2 i1, uint2 i2, uint2 i3, uint slice)
{
    float4 v0 = SpdLoadSourceImage(int2(i0), slice);
    float4 v1 = SpdLoadSourceImage(int2(i1), slice);
    float4 v2 = SpdLoadSourceImage(int2(i2), slice);
    float4 v3 = SpdLoadSourceImage(int2(i3), slice);
    return SpdReduce4(v0, v1, v2, v3);
}

float4 SpdReduceLoadSourceImage(uint2 base, uint slice)
{
    return SpdReduceLoadSourceImage4(uint2(base + uint2(0u, 0u)), uint2(base + uint2(0u, 1u)), uint2(base + uint2(1u, 0u)), uint2(base + uint2(1u, 1u)), slice);
}

void SpdDownsampleMips_0_1_LDS(uint x, uint y, uint2 workGroupID, uint localInvocationIndex, uint mip, uint slice)
{
    float4 v[4];

    int2 tex = int2(workGroupID.xy * 64u) + int2(uint2(x * 2u, y * 2u));
    int2 pix = int2(workGroupID.xy * 32u) + int2(uint2(x, y));
    v[0]     = SpdReduceLoadSourceImage(uint2(tex), slice);
    SpdStore(pix, v[0], 0u, slice);

    tex  = int2(workGroupID.xy * 64u) + int2(uint2(x * 2u + 32u, y * 2u));
    pix  = int2(workGroupID.xy * 32u) + int2(uint2(x + 16u, y));
    v[1] = SpdReduceLoadSourceImage(uint2(tex), slice);
    SpdStore(pix, v[1], 0u, slice);

    tex  = int2(workGroupID.xy * 64u) + int2(uint2(x * 2u, y * 2u + 32u));
    pix  = int2(workGroupID.xy * 32u) + int2(uint2(x, y + 16u));
    v[2] = SpdReduceLoadSourceImage(uint2(tex), slice);
    SpdStore(pix, v[2], 0u, slice);

    tex  = int2(workGroupID.xy * 64u) + int2(uint2(x * 2u + 32u, y * 2u + 32u));
    pix  = int2(workGroupID.xy * 32u) + int2(uint2(x + 16u, y + 16u));
    v[3] = SpdReduceLoadSourceImage(uint2(tex), slice);
    SpdStore(pix, v[3], 0u, slice);

    if (mip <= 1u) {
        return;
    }

    for (uint i = 0u; i < 4u; i++)
    {
        SpdStoreIntermediate(x, y, v[i]);
        ffxSpdWorkgroupShuffleBarrier();
        if (localInvocationIndex < 64u)
        {
            v[i] = SpdReduceIntermediate(uint2(x * 2u + 0u, y * 2u + 0u), uint2(x * 2u + 1u, y * 2u + 0u), uint2(x * 2u + 0u, y * 2u + 1u), uint2(x * 2u + 1u, y * 2u + 1u));
            SpdStore(int2(workGroupID.xy * 16u) + int2(uint2(x + (i % 2u) * 8u, y + (i / 2u) * 8u)), v[i], 1u, slice);
        }
        ffxSpdWorkgroupShuffleBarrier();
    }

    if (localInvocationIndex < 64u)
    {
        SpdStoreIntermediate(x + 0u, y + 0u, v[0]);
        SpdStoreIntermediate(x + 8u, y + 0u, v[1]);
        SpdStoreIntermediate(x + 0u, y + 8u, v[2]);
        SpdStoreIntermediate(x + 8u, y + 8u, v[3]);
    }
}

void SpdDownsampleMips_0_1(uint x, uint y, uint2 workGroupID, uint localInvocationIndex, uint mip, uint slice)
{
    SpdDownsampleMips_0_1_LDS(x, y, workGroupID, localInvocationIndex, mip, slice);
}

void SpdDownsampleMip_2(uint x, uint y, uint2 workGroupID, uint localInvocationIndex, uint mip, uint slice)
{
    if (localInvocationIndex < 64u)
    {
        float4 v = SpdReduceIntermediate(uint2(x * 2u + 0u, y * 2u + 0u), uint2(x * 2u + 1u, y * 2u + 0u), uint2(x * 2u + 0u, y * 2u + 1u), uint2(x * 2u + 1u, y * 2u + 1u));
        SpdStore(int2(workGroupID.xy * 8u) + int2(uint2(x, y)), v, mip, slice);
        // store to LDS, try to reduce bank conflicts
        // x 0 x 0 x 0 x 0 x 0 x 0 x 0 x 0
        // 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        // 0 x 0 x 0 x 0 x 0 x 0 x 0 x 0 x
        // 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        // x 0 x 0 x 0 x 0 x 0 x 0 x 0 x 0
        // ...
        // x 0 x 0 x 0 x 0 x 0 x 0 x 0 x 0
        SpdStoreIntermediate(x * 2u + y % 2u, y * 2u, v);
    }
}

void SpdDownsampleMip_3(uint x, uint y, uint2 workGroupID, uint localInvocationIndex, uint mip, uint slice)
{
    if (localInvocationIndex < 16u)
    {
        // x 0 x 0
        // 0 0 0 0
        // 0 x 0 x
        // 0 0 0 0
        float4 v =
            SpdReduceIntermediate(uint2(x * 4u + 0u + 0u, y * 4u + 0u), uint2(x * 4u + 2u + 0u, y * 4u + 0u), uint2(x * 4u + 0u + 1u, y * 4u + 2u), uint2(x * 4u + 2u + 1u, y * 4u + 2u));
        SpdStore(int2(workGroupID.xy * 4u) + int2(uint2(x, y)), v, mip, slice);
        // store to LDS
        // x 0 0 0 x 0 0 0 x 0 0 0 x 0 0 0
        // 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        // 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        // 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        // 0 x 0 0 0 x 0 0 0 x 0 0 0 x 0 0
        // ...
        // 0 0 x 0 0 0 x 0 0 0 x 0 0 0 x 0
        // ...
        // 0 0 0 x 0 0 0 x 0 0 0 x 0 0 0 x
        // ...
        SpdStoreIntermediate(x * 4u + y, y * 4u, v);
    }
}

void SpdDownsampleMip_4(uint x, uint y, uint2 workGroupID, uint localInvocationIndex, uint mip, uint slice)
{
    if (localInvocationIndex < 4u)
    {
        // x 0 0 0 x 0 0 0
        // ...
        // 0 x 0 0 0 x 0 0
        float4 v = SpdReduceIntermediate(uint2(x * 8u + 0u + 0u + y * 2u, y * 8u + 0u),
                                         uint2(x * 8u + 4u + 0u + y * 2u, y * 8u + 0u),
                                         uint2(x * 8u + 0u + 1u + y * 2u, y * 8u + 4u),
                                         uint2(x * 8u + 4u + 1u + y * 2u, y * 8u + 4u));
        SpdStore(int2(workGroupID.xy * 2u) + int2(uint2(x, y)), v, mip, slice);
        // store to LDS
        // x x x x 0 ...
        // 0 ...
        SpdStoreIntermediate(x + y * 2u, 0u, v);
    }
}

void SpdDownsampleMip_5(uint2 workGroupID, uint localInvocationIndex, uint mip, uint slice)
{
    if (localInvocationIndex < 1u)
    {
        // x x x x 0 ...
        // 0 ...
        float4 v = SpdReduceIntermediate(uint2(0u, 0u), uint2(1u, 0u), uint2(2u, 0u), uint2(3u, 0u));
        SpdStore(int2(workGroupID.xy), v, mip, slice);
    }
}

void SpdDownsampleMips_6_7(uint x, uint y, uint mips, uint slice)
{
    int2 tex = int2(uint2(x * 4u + 0u, y * 4u + 0u));
    int2 pix = int2(uint2(x * 2u + 0u, y * 2u + 0u));
    float4 v0  = SpdReduceLoad4(uint2(tex), slice);
    SpdStore(pix, v0, 6u, slice);

    tex       = int2(uint2(x * 4u + 2u, y * 4u + 0u));
    pix       = int2(uint2(x * 2u + 1u, y * 2u + 0u));
    float4 v1 = SpdReduceLoad4(uint2(tex), slice);
    SpdStore(pix, v1, 6u, slice);

    tex       = int2(uint2(x * 4u + 0u, y * 4u + 2u));
    pix       = int2(uint2(x * 2u + 0u, y * 2u + 1u));
    float4 v2 = SpdReduceLoad4(uint2(tex), slice);
    SpdStore(pix, v2, 6u, slice);

    tex       = int2(uint2(x * 4u + 2u, y * 4u + 2u));
    pix       = int2(uint2(x * 2u + 1u, y * 2u + 1u));
    float4 v3 = SpdReduceLoad4(uint2(tex), slice);
    SpdStore(pix, v3, 6u, slice);

    if (mips <= 7u) {
        return;
    }
    // no barrier needed, working on values only from the same thread

    float4 v = SpdReduce4(v0, v1, v2, v3);
    SpdStore(int2(uint2(x, y)), v, 7u, slice);
    SpdStoreIntermediate(x, y, v);
}

void SpdDownsampleNextFour(uint x, uint y, uint2 workGroupID, uint localInvocationIndex, uint baseMip, uint mips, uint slice)
{
    if (mips <= baseMip) {
        return;
    }
    ffxSpdWorkgroupShuffleBarrier();
    SpdDownsampleMip_2(x, y, workGroupID, localInvocationIndex, baseMip, slice);

    if (mips <= baseMip + 1u) {
        return;
    }
    ffxSpdWorkgroupShuffleBarrier();
    SpdDownsampleMip_3(x, y, workGroupID, localInvocationIndex, baseMip + 1u, slice);

    if (mips <= baseMip + 2u) {
        return;
    }
    ffxSpdWorkgroupShuffleBarrier();
    SpdDownsampleMip_4(x, y, workGroupID, localInvocationIndex, baseMip + 2u, slice);

    if (mips <= baseMip + 3u) {
        return;
    }
    ffxSpdWorkgroupShuffleBarrier();
    SpdDownsampleMip_5(workGroupID, localInvocationIndex, baseMip + 3u, slice);
}

/// Downsamples a 64x64 tile based on the work group id.
///
/// @param [in] workGroupID             index of the work group / thread group
/// @param [in] localInvocationIndex    index of the thread within the thread group in 1D
/// @param [in] mips                    the number of total MIP levels to compute for the input texture
/// @param [in] numWorkGroups           the total number of dispatched work groups / thread groups for this slice
/// @param [in] slice                   the slice of the input texture
void SpdDownsample(uint2 workGroupID, uint localInvocationIndex, uint mips, uint numWorkGroups, uint slice)
{
    // compute MIP level 0 and 1
    uint2 sub_xy = ffxRemapForWaveReduction(localInvocationIndex % 64u);
    uint x      = sub_xy.x + 8u * ((localInvocationIndex >> 6u) % 2u);
    uint y      = sub_xy.y + 8u * ((localInvocationIndex >> 7u));
    if (spdPhase != 2u) {
        SpdDownsampleMips_0_1(x, y, workGroupID, localInvocationIndex, mips, slice);

        // compute MIP level 2, 3, 4, 5
        SpdDownsampleNextFour(x, y, workGroupID, localInvocationIndex, 2u, mips, slice);
    }

    if (mips <= 6u || spdPhase == 1u) {
        return;
    }

    // reset the global atomic counter back to 0 for the next spd dispatch
    SpdResetAtomicCounter(slice);

    // After mip 5 there is only a single workgroup left that downsamples the remaining up to 64x64 texels.
    // compute MIP level 6 and 7
    SpdDownsampleMips_6_7(x, y, mips, slice);

    // compute MIP level 8, 9, 10, 11
    SpdDownsampleNextFour(x, y, uint2(0u, 0u), localInvocationIndex, 8u, mips, slice);
}
/// Downsamples a 64x64 tile based on the work group id and work group offset.
///
/// @param [in] workGroupOffset         the work group offset. it's (0,0) in case the entire input texture is downsampled.
void SpdDownsample(uint2 workGroupID, uint localInvocationIndex, uint mips, uint numWorkGroups, uint slice, uint2 workGroupOffset)
{
    SpdDownsample(workGroupID + workGroupOffset, localInvocationIndex, mips, numWorkGroups, slice);
}
