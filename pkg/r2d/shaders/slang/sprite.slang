// SPDX-License-Identifier: MIT OR Apache-2.0
#include "common.slangh"

struct Camera { float4x4 view_proj; };
[[vk::binding(0, 0)]] ConstantBuffer<Camera> camera : register(b0);
[[vk::binding(0, 1)]] Texture2D<float4> page_tex : register(t0);
[[vk::binding(1, 1)]] SamplerState page_samp : register(s0);
[[vk::binding(2, 1)]] Texture2D<float4> page_normal_tex : register(t1);

[[vk::constant_id(0)]] const bool PAGE_LINEAR = false;
[[vk::constant_id(1)]] const bool TARGET_SRGB = false;

// The unit quad uses stream 0. The remaining attributes are per instance.
struct Vertex
{
    float2 corner : TEXCOORD0;
    float2 model_x : TEXCOORD1;
    float2 model_y : TEXCOORD2;
    float2 translation : TEXCOORD3;
    float2 uv_min : TEXCOORD4;
    float2 uv_max : TEXCOORD5;
    float4 color : TEXCOORD6;
    float4 misc : TEXCOORD7;
    float4 shape : TEXCOORD8;
    float4 border_color : TEXCOORD9;
    float4 normal_axes : TEXCOORD10;
};

struct Varyings
{
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
    float4 color : TEXCOORD1;
    float4 misc : TEXCOORD2; // Light mask RGB and normal-map weight
    nointerpolation float4 shape : TEXCOORD3;
    nointerpolation float4 border_color : TEXCOORD4;
    nointerpolation float4 uv_rect : TEXCOORD5;
    nointerpolation float4 normal_axes : TEXCOORD6;
};

[shader("vertex")]
Varyings vs_main(Vertex v)
{
    float2 world = v.model_x * v.corner.x + v.model_y * v.corner.y + v.translation;
    Varyings result;
    result.position = mul(camera.view_proj, float4(world, 0.0, 1.0));
    result.uv = lerp(v.uv_min, v.uv_max, v.corner);
    result.color = v.color;
    result.misc = v.misc;
    result.shape = v.shape;
    result.border_color = v.border_color;
    result.uv_rect = float4(v.uv_min, v.uv_max);
    result.normal_axes = v.normal_axes;
    return result;
}

// Stay half a texel inside the atlas entry even when flipped. A sub-texel
// interval samples its midpoint, clamped to the centers of touched texels.
float2 page_uv(Varyings v)
{
    uint width, height;
    page_tex.GetDimensions(width, height);
    float2 dims = float2(width, height);
    float2 inset = 0.5 / dims;
    float2 lo = min(v.uv_rect.xy, v.uv_rect.zw);
    float2 hi = max(v.uv_rect.xy, v.uv_rect.zw);
    float2 mid = clamp((lo + hi) * 0.5, (floor(lo * dims) + 0.5) / dims, (ceil(hi * dims) - 0.5) / dims);
    bool2 narrow = lo + inset > hi - inset;
    return clamp(v.uv, select(narrow, mid, lo + inset), select(narrow, mid, hi - inset));
}

float4 premultiply(float4 c)
{
    return float4(c.rgb * c.a, c.a);
}

float3 straight_rgb(float4 c)
{
    return c.a > 0.0 ? saturate(c.rgb / max(c.a, 1e-6)) : float3(0.0);
}

// Positive shape.x denotes a rounded rectangle. Evaluate derivatives before
// selecting the path so a mixed batch keeps uniform control flow.
float4 shape_rgba(Varyings v)
{
    float2 extent = v.shape.xy;
    float radius = clamp(v.shape.z, 0.0, min(extent.x, extent.y));
    float2 q = abs(v.uv) - extent + radius;
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float aa = max(length(float2(ddx(d), ddy(d))), 1e-6);
    float outer = saturate(0.5 - d / aa);
    float border = v.shape.w;
    float inner = border > 0.0 ? saturate(0.5 - (d + border) / aa) : 1.0;
    return lerp(premultiply(v.border_color), premultiply(v.color), inner) * outer;
}

float4 sprite_texel(Varyings v, float2 uv)
{
    float4 texel = page_tex.Sample(page_samp, uv);
    return v.shape.x == -2.0 ? float4(1.0) : texel;
}

// An offset alpha sample provides the underlay for outlined glyphs.
float4 underlay(Varyings v, float2 uv)
{
    if (v.shape.x != -1.0)
        return float4(0.0);
    float a = page_tex.SampleLevel(page_samp, uv + v.shape.yz, 0.0).a * v.border_color.a;
    return float4(v.border_color.rgb * a, a);
}

float4 modulate(float4 texel, float4 color)
{
    return float4(texel.rgb * color.rgb * color.a, texel.a * color.a);
}

// Screen sprites blend in gamma space. Pages are already premultiplied.
[shader("fragment")]
float4 fs_main(Varyings v) : SV_Target0
{
    float2 uv = page_uv(v);
    float4 texel = sprite_texel(v, uv);
    float4 shape = shape_rgba(v);
    if (PAGE_LINEAR)
        texel.rgb = linear_to_srgb(straight_rgb(texel)) * texel.a;
    float4 sprite = modulate(texel, v.color);
    sprite += (1.0 - sprite.a) * underlay(v, uv);
    float4 result = v.shape.x > 0.0 ? shape : sprite;
    if (TARGET_SRGB)
        result.rgb = srgb_to_linear(straight_rgb(result)) * result.a;
    return result;
}

struct Scene
{
    float4 albedo : SV_Target0;
    float4 normal : SV_Target1;
    float4 mask : SV_Target2;
};

// Shapes and underlays contribute a flat +Z normal and no normal-map weight.
Scene flat_scene(float4 rgba, float3 layers)
{
    return { rgba, float4(0.5, 0.5, 1.0, 1.0) * rgba.a, float4(layers, 1.0) * rgba.a };
}

[shader("fragment")]
Scene fs_scene(Varyings v)
{
    float2 uv = page_uv(v);
    float4 albedo = modulate(sprite_texel(v, uv), v.color);
    float3 n = page_normal_tex.Sample(page_samp, uv).rgb * 2.0 - 1.0;
    float4 shape = shape_rgba(v);
    if (v.shape.x > 0.0)
        return flat_scene(shape, v.misc.rgb);

    // Turn image-space X and Y onto the screen, accounting for rotation and flips.
    float2 turned = v.normal_axes.xy * n.x + v.normal_axes.zw * n.y;
    float3 mapped = float3(turned, n.z) * 0.5 + 0.5;
    float3 enc = lerp(float3(0.5, 0.5, 1.0), mapped, v.misc.w);
    Scene below = flat_scene((1.0 - albedo.a) * underlay(v, uv), v.misc.rgb);
    // Source alpha drives layer occlusion even for flat sprites. Only the
    // normal-mapped pipeline adds it to the destination normal-map weight.
    return { albedo + below.albedo, float4(enc * albedo.a, albedo.a) + below.normal,
             float4(v.misc.rgb, 1.0) * albedo.a + below.mask };
}
