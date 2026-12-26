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

#define BIND_SRV_DILATED_REACTIVE_MASKS
[[vk::binding(0, 0)]] Texture2D<float4> r_dilated_reactive_masks;
#define BIND_SRV_DILATED_MOTION_VECTORS
[[vk::binding(1, 0)]] Texture2D<float4> r_dilated_motion_vectors;
#define BIND_SRV_DILATED_DEPTH
[[vk::binding(2, 0)]] Texture2D<float4> r_dilated_depth;
#define BIND_SRV_INTERNAL_UPSCALED
[[vk::binding(3, 0)]] Texture2D<float4> r_internal_upscaled_color;

#define BIND_UAV_UPSCALED_OUTPUT
[[vk::binding(64, 0)]] [format("rgba16f")] WTexture2D<float4> rw_upscaled_output;

#define BIND_CB_FSR3UPSCALER
[[vk::binding(128, 0)]] ConstantBuffer<cbFSR3Upscaler_t> cbFSR3Upscaler;

#include "callbacks.slang"
#include "common.slang"
#include "debug_view.slang"

[shader("compute")]
[numthreads(8, 8, 1)]
void CS(uint3 iPxPos_ : SV_DispatchThreadID)
{
    int2 iPxPos = int2(iPxPos_.xy);
    DebugView(iPxPos);
}
