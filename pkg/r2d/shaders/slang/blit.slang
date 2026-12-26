// SPDX-License-Identifier: MIT OR Apache-2.0
#include "common.slangh"

[[vk::binding(0, 0)]] Texture2D<float4> scene_tex : register(t0);
[[vk::binding(1, 0)]] SamplerState scene_samp : register(s0);

struct Varyings
{
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
};

[shader("vertex")]
Varyings vs_main(uint vid : SV_VertexID)
{
    float4 p = fullscreen_position(vid);
    // Clip y points up, texture row zero is at the top.
    return { p, float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5) };
}

// The scene stores sRGB code values. Decode only for an encode-on-store target.
[shader("fragment")]
float4 fs_main(Varyings v) : SV_Target0
{
    return float4(srgb_to_linear(scene_tex.Sample(scene_samp, v.uv).rgb), 1.0);
}

[shader("fragment")]
float4 fs_main_unorm(Varyings v) : SV_Target0
{
    return float4(scene_tex.Sample(scene_samp, v.uv).rgb, 1.0);
}
