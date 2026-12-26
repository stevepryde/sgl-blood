// SPDX-License-Identifier: MIT OR Apache-2.0

[[vk::binding(14, 0)]] Texture2D<float4> src_tex;
[[vk::binding(15, 0)]] Texture2D<float4> bloom_tex;
[[vk::binding(16, 0)]] SamplerState lin_sampler;

float2 source_size()
{
    uint w, h;
    src_tex.GetDimensions(w, h);
    return float2(w, h);
}

float luma_rec709(float3 c)
{
    return dot(c, float3(.2126, .7152, .0722));
}

float karis_weight(float3 c)
{
    return 1.0 / (1.0 + luma_rec709(c));
}

float3 finite_rgb(float3 c)
{
    let ok = bool3((asuint(c.r) & 0x7f800000u) != 0x7f800000u, (asuint(c.g) & 0x7f800000u) != 0x7f800000u,
                   (asuint(c.b) & 0x7f800000u) != 0x7f800000u);
    return clamp(select(ok, c, float3(0.0)), float3(0.0), float3(65000.0));
}

float3 soft_threshold(float3 c_in, float threshold, float knee)
{
    let c = finite_rgb(c_in);
    let br = max(c.r, max(c.g, c.b));
    let rq = clamp(br - threshold + knee, 0.0, 2.0 * knee);
    let w = (rq * rq) / max(4.0 * knee, 1e-5);
    let contrib = max(w, br - threshold) / max(br, 1e-5);
    // Clamp extreme single-pixel specular spikes so bloom glows gently on lamps/bulbs
    return min(c * contrib, float3(6.0));
}

// Troy Sobotka AgX Filmic Tone Mapping (with subtle Punchy look)
float3 agx_default_contrast_approx(float3 x)
{
    let x2 = x * x;
    let x4 = x2 * x2;
    return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
}

float3 agx_tonemap(float3 val)
{
    // Multiply row vectors by the transposed AgX matrices (linear sRGB -> AgX working space)
    let agx_mat = float3x3(float3(0.842479062253094, 0.0423282422610123, 0.0423756549057051),
                           float3(0.0784335999999992, 0.878468636469772, 0.0784336),
                           float3(0.0792237451477643, 0.0791661274605434, 0.879142973793104));
    let agx_mat_inv = float3x3(float3(1.19687900512017, -0.0528968517574562, -0.0529716355144438),
                               float3(-0.0980208811401368, 1.15190312990417, -0.0980434501171241),
                               float3(-0.0990297440797205, -0.0989611768448433, 1.15107367264116));
    let min_ev = -12.47393;
    let max_ev = 4.026069;

    var v = max(val, float3(1e-6));
    v = mul(v, agx_mat);
    v = clamp(log2(max(v, float3(1e-6))), float3(min_ev), float3(max_ev));
    v = (v - min_ev) / (max_ev - min_ev);
    v = agx_default_contrast_approx(v);

    // AgX Punchy look
    let luma = dot(v, float3(0.2126, 0.7152, 0.0722));
    v = pow(max(v, float3(0.0)), float3(1.20));
    v = float3(luma) + (v - float3(luma)) * 1.32;

    v = mul(v, agx_mat_inv);
    return saturate(v);
}

// SPDX-License-Identifier: MIT OR Apache-2.0
// Preserve the Phase 10 RGB bloom kernel. Accumulate five log-luminance
// scales in spare alpha via Phase 11 tent upsampling and additive blending.
// Pass 1: Bright extraction + Karis-averaged 13-tap downsample (Jimenez 2014 Call of Duty bloom)
[shader("fragment")]
float4 meter(Screen s) : SV_Target0
{
    let texel = 1.0 / source_size();
    let uv = s.uv;

    let a =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(-2.0, 2.0), 0.0).rgb, 1.25, 0.45);
    let b =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(0.0, 2.0), 0.0).rgb, 1.25, 0.45);
    let c =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(2.0, 2.0), 0.0).rgb, 1.25, 0.45);
    let d =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(-2.0, 0.0), 0.0).rgb, 1.25, 0.45);
    let raw = finite_rgb(src_tex.SampleLevel(lin_sampler, uv, 0.).rgb);
    let e = soft_threshold(raw, 1.25, 0.45);
    let f =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(2.0, 0.0), 0.0).rgb, 1.25, 0.45);
    let g =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(-2.0, -2.0), 0.0).rgb, 1.25, 0.45);
    let h =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(0.0, -2.0), 0.0).rgb, 1.25, 0.45);
    let i =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(2.0, -2.0), 0.0).rgb, 1.25, 0.45);

    let j =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(-1.0, 1.0), 0.0).rgb, 1.25, 0.45);
    let k =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(1.0, 1.0), 0.0).rgb, 1.25, 0.45);
    let l =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(-1.0, -1.0), 0.0).rgb, 1.25, 0.45);
    let m =
        soft_threshold(src_tex.SampleLevel(lin_sampler, uv + texel * float2(1.0, -1.0), 0.0).rgb, 1.25, 0.45);

    let g0 = (a + b + d + e) * 0.25;
    let g1 = (b + c + e + f) * 0.25;
    let g2 = (d + e + g + h) * 0.25;
    let g3 = (e + f + h + i) * 0.25;
    let g4 = (j + k + l + m) * 0.25;

    let w0 = karis_weight(g0) * 0.125;
    let w1 = karis_weight(g1) * 0.125;
    let w2 = karis_weight(g2) * 0.125;
    let w3 = karis_weight(g3) * 0.125;
    let w4 = karis_weight(g4) * 0.5;
    let col = (g0 * w0 + g1 * w1 + g2 * w2 + g3 * w3 + g4 * w4) / max(w0 + w1 + w2 + w3 + w4, 1e-5);
    return float4(col, log2(clamp(luma_rec709(raw), 1e-5, 65000.0)));
}

// Progressive 13-tap downsample for bloom pyramid mips 1..4
[shader("fragment")]
float4 reduce_meter(Screen s) : SV_Target0
{
    let texel = 1.0 / source_size();
    let uv = s.uv;
    let a = src_tex.SampleLevel(lin_sampler, uv + texel * float2(-2.0, 2.0), 0.0);
    let b = src_tex.SampleLevel(lin_sampler, uv + texel * float2(0.0, 2.0), 0.0);
    let c = src_tex.SampleLevel(lin_sampler, uv + texel * float2(2.0, 2.0), 0.0);
    let d = src_tex.SampleLevel(lin_sampler, uv + texel * float2(-2.0, 0.0), 0.0);
    let e = src_tex.SampleLevel(lin_sampler, uv, 0.0);
    let f = src_tex.SampleLevel(lin_sampler, uv + texel * float2(2.0, 0.0), 0.0);
    let g = src_tex.SampleLevel(lin_sampler, uv + texel * float2(-2.0, -2.0), 0.0);
    let h = src_tex.SampleLevel(lin_sampler, uv + texel * float2(0.0, -2.0), 0.0);
    let i = src_tex.SampleLevel(lin_sampler, uv + texel * float2(2.0, -2.0), 0.0);
    let j = src_tex.SampleLevel(lin_sampler, uv + texel * float2(-1.0, 1.0), 0.0);
    let k = src_tex.SampleLevel(lin_sampler, uv + texel * float2(1.0, 1.0), 0.0);
    let l = src_tex.SampleLevel(lin_sampler, uv + texel * float2(-1.0, -1.0), 0.0);
    let m = src_tex.SampleLevel(lin_sampler, uv + texel * float2(1.0, -1.0), 0.0);

    var col = e * 0.125;
    col += (a + c + g + i) * 0.03125;
    col += (b + d + f + h) * 0.0625;
    col += (j + k + l + m) * 0.125;
    return col;
}

[shader("fragment")]
float4 upsample(Screen s) : SV_Target0
{
    let t = .69 / source_size();
    let e = float2(t.x, -t.y);
    return .25 *
           (src_tex.SampleLevel(lin_sampler, s.uv + t, 0.) + src_tex.SampleLevel(lin_sampler, s.uv - t, 0.) +
            src_tex.SampleLevel(lin_sampler, s.uv + e, 0.) + src_tex.SampleLevel(lin_sampler, s.uv - e, 0.));
}

[shader("fragment")]
float4 display(Screen s) : SV_Target0
{
    let raw = finite_rgb(src_tex.SampleLevel(lin_sampler, s.uv, 0.).rgb);
    let bloom = bloom_tex.SampleLevel(lin_sampler, s.uv, 0.);
    let key = bloom.a * .2;
    let exposure = -.11 + (.89 - 1.) * clamp(key + 2.47, -4., 3.);
    let hdr = (raw + bloom.rgb * (.065 / 5.)) * exp2(exposure);
    let shadows = 1. - smoothstep(.015, .21, luma_rec709(hdr));
    let graded = pow(max(hdr, float3(0.)), float3(1. / lerp(1., 1.035, shadows)));
    let color = agx_tonemap(graded);
    let sat = .94 * lerp(1., .97, smoothstep(.6, 1., luma_rec709(color)));
    let encoded = lerp(float3(luma_rec709(color)), color, sat);
    // UNORM receives display values directly. Undo the transfer once if
    // the attachment itself will encode this result on store.
    if (get_OUTPUT_SRGB())
    {
        let c = saturate(encoded);
        return float4(select(c <= float3(.04045), c / 12.92, pow((c + .055) / 1.055, float3(2.4))), 1.);
    }
    return float4(encoded, 1.);
}
