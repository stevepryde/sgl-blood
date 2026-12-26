// SPDX-License-Identifier: MIT OR Apache-2.0

struct Light
{
    float4 pos_half;     // World position and half extent
    float4 color_energy;
    float4 params;       // Height, shadow slot + 1, analytic radius, falloff
    float4 mask;         // RGB selectors for layers 1, 2 and 4
};

struct Uniforms
{
    float4x4 view_proj;
    float4 screen;       // Width, height, world-to-screen y sign, padding
    Light lights[32];
};

[[vk::binding(0, 0)]] ConstantBuffer<Uniforms> frame : register(b0);
[[vk::binding(1, 0)]] Texture2D<float4> normal_tex : register(t0);
[[vk::binding(2, 0)]] Texture2D<float4> mask_tex : register(t1);
[[vk::binding(3, 0)]] Texture2DArray<float4> shadow_tex : register(t2);
[[vk::binding(0, 1)]] Texture2D<float4> cookie_tex : register(t3);
[[vk::binding(1, 1)]] SamplerState cookie_samp : register(s0);

struct Varyings
{
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
    float2 world : TEXCOORD1;
    nointerpolation uint light_index : TEXCOORD2;
};

// LightPass selects the light with firstInstance. Keep it in the index on Metal.
[shader("vertex")]
Varyings vs_light(uint vid : SV_VertexID, uint inst : SV_VulkanInstanceID)
{
    float2 corners[6] = {
        float2(0, 0), float2(1, 0), float2(1, 1),
        float2(0, 0), float2(1, 1), float2(0, 1)
    };
    float2 corner = corners[vid];
    Light light = frame.lights[inst];
    float2 world = light.pos_half.xy + (corner - 0.5) * light.pos_half.zw * 2.0;
    // Keep the cookie upright even under a y-up camera.
    float2 uv = float2(corner.x, frame.screen.z < 0.0 ? 1.0 - corner.y : corner.y);
    return { mul(frame.view_proj, float4(world, 0.0, 1.0)), uv, world, inst };
}

// Each RGBA layer packs four shadow masks. Clamp the 3x3 box to the viewport.
float shadow_factor(uint slot, int2 pixel, int2 bounds)
{
    float lit = 0.0;
    for (int dy = -1; dy <= 1; ++dy)
    {
        for (int dx = -1; dx <= 1; ++dx)
        {
            int2 p = clamp(pixel + int2(dx, dy), int2(0), bounds);
            lit += shadow_tex.Load(int4(p, int(slot / 4), 0))[slot % 4];
        }
    }
    return lit / 9.0;
}

[shader("fragment")]
float4 fs_light(Varyings v) : SV_Target0
{
    Light light = frame.lights[v.light_index];
    float4 cookie = cookie_tex.Sample(cookie_samp, v.uv);
    int2 bounds = int2(frame.screen.xy) - 1;
    int2 pixel = clamp(int2(v.position.xy), int2(0), bounds);
    float3 n = normal_tex.Load(int3(pixel, 0)).rgb * 2.0 - 1.0;
    float4 mask = mask_tex.Load(int3(pixel, 0));
    float coverage = saturate(dot(mask.rgb, light.mask.rgb));

    // Normals are screen-space y-down. Unmapped and directionless samples
    // receive full intensity, including a zero-height light on this pixel.
    float3 l = float3((light.pos_half.xy - v.world) * float2(1.0, frame.screen.z), light.params.x);
    float nl = length(n);
    float ll = length(l);
    float diffuse = 1.0;
    if (nl > 0.001 && ll >= 1e-6)
        diffuse = max(dot(n / nl, l / ll), 0.0);
    float factor = lerp(1.0, diffuse, mask.a);

    float shadow = 1.0;
    if (light.params.y > 0.0)
        shadow = shadow_factor(uint(light.params.y) - 1, pixel, bounds);

    float2 q = v.uv * 2.0 - 1.0;
    float s2 = dot(q, q);
    float bell = max(1.0 - s2, 0.0);
    float analytic = bell * bell / (1.0 + light.params.w * s2);
    float3 intensity = light.params.z > 0.0 ? float3(analytic) : cookie.rgb * cookie.a;
    return float4(intensity * light.color_energy.rgb * light.color_energy.w * factor * coverage * shadow, 0.0);
}

[shader("vertex")]
float4 vs_shadow(float2 pos : TEXCOORD0) : SV_Position
{
    return mul(frame.view_proj, float4(pos, 0.0, 1.0));
}

[shader("fragment")]
float4 fs_shadow() : SV_Target0
{
    // The pipeline write mask selects this light's channel.
    return float4(0.0);
}
