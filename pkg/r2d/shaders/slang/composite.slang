// SPDX-License-Identifier: MIT OR Apache-2.0
#include "common.slangh"

struct Uniforms { float4 modulate; };
[[vk::binding(0, 0)]] ConstantBuffer<Uniforms> frame : register(b0);
[[vk::binding(1, 0)]] Texture2D<float4> albedo_tex : register(t0);
[[vk::binding(2, 0)]] Texture2D<float4> accum_tex : register(t1);

[shader("vertex")]
float4 vs_main(uint vid : SV_VertexID) : SV_Position
{
    return fullscreen_position(vid);
}

// Godot add-mode lighting. All three operands use the same lighting space.
float3 combine(int2 pixel)
{
    float3 albedo = albedo_tex.Load(int3(pixel, 0)).rgb;
    float3 accum = accum_tex.Load(int3(pixel, 0)).rgb;
    return saturate(albedo * (frame.modulate.rgb + accum));
}

[shader("fragment")]
float4 fs_main(float4 position : SV_Position) : SV_Target0
{
    return float4(combine(int2(position.xy)), 1.0);
}

[shader("fragment")]
float4 fs_main_linear(float4 position : SV_Position) : SV_Target0
{
    return float4(linear_to_srgb(combine(int2(position.xy))), 1.0);
}
