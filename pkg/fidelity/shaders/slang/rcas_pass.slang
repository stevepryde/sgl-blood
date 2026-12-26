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

#define BIND_SRV_INPUT_EXPOSURE
[[vk::binding(0, 0)]] Texture2D<float4> r_input_exposure;
#define BIND_SRV_RCAS_INPUT
[[vk::binding(1, 0)]] Texture2D<float4> r_rcas_input;

#define BIND_UAV_UPSCALED_OUTPUT
[[vk::binding(64, 0)]] [format("rgba16f")] WTexture2D<float4> rw_upscaled_output;

#define BIND_CB_RCAS
[[vk::binding(129, 0)]] ConstantBuffer<cbRCAS_t> cbRCAS;

#include "callbacks.slang"
#include "rcas.slang"

[shader("compute")]
[numthreads(64, 1, 1)]
void CS(uint3 LocalThreadId_ : SV_GroupThreadID, uint3 WorkGroupId_ : SV_GroupID, uint3 Dtid_ : SV_DispatchThreadID)
{
    uint3 LocalThreadId = uint3(LocalThreadId_.xyz);
    uint3 WorkGroupId = uint3(WorkGroupId_.xyz);
    uint3 Dtid = uint3(Dtid_.xyz);
    RCAS(LocalThreadId, WorkGroupId, Dtid);
}
