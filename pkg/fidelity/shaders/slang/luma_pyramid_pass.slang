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

#define BIND_SRV_CURRENT_LUMA
[[vk::binding(0, 0)]] Texture2D<float4> r_current_luma;
#define BIND_SRV_FARTHEST_DEPTH
[[vk::binding(1, 0)]] Texture2D<float4> r_farthest_depth;

#define BIND_UAV_SPD_GLOBAL_ATOMIC
[[vk::binding(64, 0)]] RWStructuredBuffer<Atomic<uint>> rw_spd_global_atomic;
#define BIND_UAV_FRAME_INFO
[[vk::binding(65, 0)]] [format("r32f")] RWTexture2D<float4> rw_frame_info;

#if SPD_PHASE == 2
// The tail only reads. Keep a typed image in SPIR-V. Slang rejects
// read-write RGBA16Float for WGSL, so the embedder narrows that view.
#ifdef SGL_NATIVE_SPIRV
[[vk::binding(71, 0)]] [format("rgba16f")] RWTexture2D<float4> rw_spd_mip5;
#else
[[vk::binding(71, 0)]] RWTexture2D<float4> rw_spd_mip5;
#endif
#else
[[vk::binding(71, 0)]] [format("rgba16f")] WTexture2D<float4> rw_spd_mip5;
#endif
#define BIND_UAV_FARTHEST_DEPTH_MIP1
[[vk::binding(72, 0)]] [format("rgba16f")] WTexture2D<float4> rw_farthest_depth_mip1;

#define BIND_CB_FSR3UPSCALER
[[vk::binding(128, 0)]] ConstantBuffer<cbFSR3Upscaler_t> cbFSR3Upscaler;
#define BIND_CB_SPD
[[vk::binding(129, 0)]] ConstantBuffer<cbSPD_t> cbSPD;

#include "callbacks.slang"
#include "common.slang"
#include "luma_pyramid.slang"

[shader("compute")]
[numthreads(256, 1, 1)]
void CS(uint3 WorkGroupId_ : SV_GroupID, uint LocalThreadIndex_ : SV_GroupIndex)
{
    uint3 WorkGroupId = uint3(WorkGroupId_.xyz);
    uint LocalThreadIndex = LocalThreadIndex_;
    ComputeAutoExposure(WorkGroupId, LocalThreadIndex);
}
