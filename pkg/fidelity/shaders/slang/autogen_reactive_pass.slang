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

#define BIND_SRV_INPUT_OPAQUE_ONLY
[[vk::binding(0, 0)]] Texture2D<float4> r_input_opaque_only;
#define BIND_SRV_INPUT_COLOR
[[vk::binding(1, 0)]] Texture2D<float4> r_input_color_jittered;

#define BIND_UAV_AUTOREACTIVE
[[vk::binding(64, 0)]] [format("rgba8")] WTexture2D<float4> rw_output_autoreactive;

#define BIND_CB_REACTIVE
[[vk::binding(129, 0)]] ConstantBuffer<cbGenerateReactive_t> cbGenerateReactive;

#include "callbacks.slang"
#include "common.slang"

[shader("compute")]
[numthreads(8, 8, 1)]
void CS(uint3 uGroupId_ : SV_GroupID, uint3 uGroupThreadId_ : SV_GroupThreadID)
{
    uint2 uGroupId = uint2(uGroupId_.xy);
    uint2 uGroupThreadId = uint2(uGroupThreadId_.xy);
    uint2 uDispatchThreadId = uGroupId * uint2(8, 8) + uGroupThreadId;

    float3 ColorPreAlpha = LoadOpaqueOnly( int2(uDispatchThreadId) ).rgb;
    float3 ColorPostAlpha = LoadInputColor(uDispatchThreadId).rgb;

    if ((GenReactiveFlags() & FFX_FSR3UPSCALER_AUTOREACTIVEFLAGS_APPLY_TONEMAP) != 0u)
    {
        ColorPreAlpha = Tonemap(ColorPreAlpha);
        ColorPostAlpha = Tonemap(ColorPostAlpha);
    }

    if ((GenReactiveFlags() & FFX_FSR3UPSCALER_AUTOREACTIVEFLAGS_APPLY_INVERSETONEMAP) != 0u)
    {
        ColorPreAlpha = InverseTonemap(ColorPreAlpha);
        ColorPostAlpha = InverseTonemap(ColorPostAlpha);
    }

    float3 delta = abs(ColorPostAlpha - ColorPreAlpha);
    uint flags = GenReactiveFlags();
    float reactive = (flags & FFX_FSR3UPSCALER_AUTOREACTIVEFLAGS_USE_COMPONENTS_MAX) != 0u
        ? max(delta.x, max(delta.y, delta.z)) : length(delta);
    reactive *= GenReactiveScale();
    if ((flags & FFX_FSR3UPSCALER_AUTOREACTIVEFLAGS_APPLY_THRESHOLD) != 0u)
        reactive = reactive < GenReactiveThreshold() ? 0.0f : GenReactiveBinaryValue();

    StoreAutoReactive(int2(uDispatchThreadId), reactive);
}
