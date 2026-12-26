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

[[vk::binding(193, 0)]] SamplerState s_LinearClamp;

#define BIND_SRV_RECONSTRUCTED_PREV_NEAREST_DEPTH
[[vk::binding(0, 0)]] Texture2D<uint4> r_reconstructed_previous_nearest_depth;
#define BIND_SRV_DILATED_MOTION_VECTORS
[[vk::binding(1, 0)]] Texture2D<float4> r_dilated_motion_vectors;
#define BIND_SRV_DILATED_DEPTH
[[vk::binding(2, 0)]] Texture2D<float4> r_dilated_depth;
#define BIND_SRV_REACTIVE_MASK
[[vk::binding(3, 0)]] Texture2D<float4> r_reactive_mask;
#define BIND_SRV_TRANSPARENCY_AND_COMPOSITION_MASK
[[vk::binding(4, 0)]] Texture2D<float4> r_transparency_and_composition_mask;
#define BIND_SRV_ACCUMULATION
[[vk::binding(5, 0)]] Texture2D<float4> r_accumulation;
#define BIND_SRV_SHADING_CHANGE
[[vk::binding(6, 0)]] Texture2D<float4> r_shading_change;
#define BIND_SRV_CURRENT_LUMA
[[vk::binding(7, 0)]] Texture2D<float4> r_current_luma;
#define BIND_SRV_INPUT_EXPOSURE
[[vk::binding(8, 0)]] Texture2D<float4> r_input_exposure;

#define BIND_UAV_DILATED_REACTIVE_MASKS
[[vk::binding(64, 0)]] [format("rgba8")] WTexture2D<float4> rw_dilated_reactive_masks;
#define BIND_UAV_NEW_LOCKS
[[vk::binding(65, 0)]] [format("r32f")] RWTexture2D<float4> rw_new_locks;
#define BIND_UAV_ACCUMULATION
[[vk::binding(66, 0)]] [format("rgba8")] WTexture2D<float4> rw_accumulation;

#define BIND_CB_FSR3UPSCALER
[[vk::binding(128, 0)]] ConstantBuffer<cbFSR3Upscaler_t> cbFSR3Upscaler;

#include "callbacks.slang"
#include "common.slang"
#include "prepare_reactivity.slang"

[shader("compute")]
[numthreads(8, 8, 1)]
void CS(uint3 iDispatchThreadId_ : SV_DispatchThreadID)
{
    int2 iDispatchThreadId = int2(iDispatchThreadId_.xy);
    PrepareReactivity(iDispatchThreadId);
}
