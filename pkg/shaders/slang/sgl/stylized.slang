// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/color_space.slang>
float sgl_toon_step_explicit(float edge, float softness, float x, float filter_width) {
    let half_w = max(0.5 * max(softness, 0.0), 0.5 * max(filter_width, 1e-6));
    return smoothstep(edge - half_w, edge + half_w, x);
}
// Hard stepped toon threshold with exact 1-pixel Euclidean derivative antialiasing.
// @uniform_control_flow
float sgl_toon_step_aa(float edge, float x) {
    let fw = length(float2(ddx(x), ddy(x)));
    return sgl_toon_step_explicit(edge, 0.0, x, fw);
}
// Smooth/hard configurable toon ramp: `softness == 0` yields a 1px AA crisp cel edge;
// `softness > 0` widens the ramp smoothly while never narrower than 1 pixel.
// @uniform_control_flow
float sgl_toon_ramp_aa(float edge, float softness, float x) {
    let fw = length(float2(ddx(x), ddy(x)));
    return sgl_toon_step_explicit(edge, softness, x, fw);
}
// N-band quantized cel ramp (bands >= 1) in [0, 1] with derivative AA across every band boundary.
float sgl_toon_bands_explicit(float x, float bands, float softness, float filter_width) {
    let n = max(floor(bands), 1.0);
    let u = clamp(x, 0.0, 1.0) * n;
    let idx = min(floor(u), n - 1.0);
    let frac_u = u - idx;
    let fw = filter_width * n;
    let t = sgl_toon_step_explicit(0.5, softness * n, frac_u, fw);
    return (idx + t) / n;
}
float3 sgl_shadow_tint(float3 albedo, float3 shadow_tint, float lit_band, float min_shadow_luma) {
    let clean_albedo = max(albedo, float3(0.0));
    let clean_tint = clamp(shadow_tint, float3(0.0), float3(1.0));
    let t = saturate(lit_band);
    let v = max(clean_albedo.r, max(clean_albedo.g, clean_albedo.b));
    if (v <= 1e-6) {
        return float3(0.0);
    }
    // Multiply chroma and renormalize to target shadow value so hue shifts without black crush.
    let raw_shaded = clean_albedo * clean_tint;
    let raw_peak = max(raw_shaded.r, max(raw_shaded.g, raw_shaded.b));
    let target_luma = max(luminance(clean_tint), clamp(min_shadow_luma, 0.0, 1.0));
    let target_peak = v * clamp(target_luma, 0.0, 1.0);
    let chroma_preserved = select(raw_peak > 1e-6,
        raw_shaded * (max(raw_peak, target_peak) / raw_peak),
        clean_albedo * target_luma);
    return lerp(chroma_preserved, clean_albedo, t);
}
// `light_gate`: 0 = omnidirectional rim, 1 = sunlit-side only (gated by N·L and shadow visibility).
// `up_gate`:    0 = all orientations, >0 = suppresses downward-facing underbellies via smoothstep(-0.2, 0.4, N.y).
float3 sgl_fresnel_rim_explicit(
    float3 normal, float3 view, float3 toward_light,
    float3 rim_color, float rim_power, float rim_threshold, float rim_softness,
    float light_visibility, float light_gate, float up_gate, float fw
) {
    let nv = saturate(dot(normal, view));
    let grazing = pow(max(1.0 - nv, 0.0), max(rim_power, 0.1));
    let mask = sgl_toon_step_explicit(rim_threshold, rim_softness, grazing, fw);
    let nl_mask = saturate(dot(normal, toward_light)) * saturate(light_visibility);
    let lit_weight = lerp(1.0, nl_mask, saturate(light_gate));
    let sky_weight = lerp(1.0, smoothstep(-0.2, 0.4, normal.y), saturate(up_gate));
    return rim_color * (mask * lit_weight * sky_weight);
}
float3 sgl_foliage_translucency(
    float3 normal, float3 view, float3 toward_light,
    float3 transmission_color, float thickness,
    float normal_distortion, float power, float ambient_backscatter
) {
    let back_ndl = saturate(-dot(normal, toward_light));
    let raw_dir = -toward_light + normal * normal_distortion;
    let len2 = dot(raw_dir, raw_dir);
    let perturbed_light = select(len2 > 1e-12, raw_dir * rsqrt(max(len2, 1e-12)), -toward_light);
    let v_dot_bl = saturate(dot(view, perturbed_light));
    let p = clamp(power, 1.0, 64.0);
    // Energy-normalized forward-scattering phase lobe: integral over sphere <= 1.
    let forward_lobe = pow(v_dot_bl, p) * ((p + 2.0) * 0.15915494309);
    let attenuation = exp(-max(thickness, 0.0) * 2.0);
    return transmission_color * attenuation * (back_ndl * 0.31830988618 + forward_lobe * (0.25 + 0.75 * back_ndl) + ambient_backscatter * 0.31830988618);
}

// @uniform_control_flow
float sgl_toon_bands_aa(float x, float bands, float softness) {
    return sgl_toon_bands_explicit(x,bands,softness,length(float2(ddx(x),ddy(x))));
}
// @uniform_control_flow
float3 sgl_fresnel_rim(float3 normal,float3 view,float3 toward_light,float3 rim_color,float rim_power,
    float rim_threshold,float rim_softness,float light_visibility,float light_gate,float up_gate) {
    let grazing = pow(max(1.0-saturate(dot(normal,view)),0.0),max(rim_power,0.1));
    return sgl_fresnel_rim_explicit(normal,view,toward_light,rim_color,rim_power,rim_threshold,rim_softness,
        light_visibility,light_gate,up_gate,length(float2(ddx(grazing),ddy(grazing))));
}
