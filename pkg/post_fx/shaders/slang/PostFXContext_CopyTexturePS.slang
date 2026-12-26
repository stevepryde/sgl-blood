// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of the HLSL CopyTexturePS string in DiligentFX PostProcess/Common/src/PostFXContext.cpp
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.
// CopyTextureColor's: no effect copies a depth buffer (PROVENANCE.md DFX-72).

#include "PostFXContext_ScreenTriangleVS.slang"

struct PSInput
{
    float4 Position : SV_Position;
    float2 Texcoord : TEXCOORD0;
};

[[vk::binding(0, 0)]] Texture2D<float4> g_Texture;
[[vk::binding(1, 0)]] SamplerState g_Texture_sampler;

[shader("fragment")]
float4 copyColor(PSInput PSIn) : SV_Target0
{
    return g_Texture.Sample(g_Texture_sampler, PSIn.Texcoord);
}
