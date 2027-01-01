// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Filament normal filtering (../../LICENSE-filament.txt).
static const float SGL_MIN_PERCEPTUAL_ROUGHNESS = 0.045;
static const float SGL_TOKSVIG_LENGTH_FLOOR = 0.994;
static const float SGL_TOKSVIG_MAX_VARIANCE = 0.5;
static const float PBR_MIN_PERCEPTUAL_ROUGHNESS = SGL_MIN_PERCEPTUAL_ROUGHNESS;
static const float PBR_TOKSVIG_LENGTH_FLOOR = SGL_TOKSVIG_LENGTH_FLOOR;
static const float PBR_TOKSVIG_MAX_VARIANCE = SGL_TOKSVIG_MAX_VARIANCE;
float sgl_geometric_normal_variance_explicit(float3 du, float3 dv, float variance_scale, float max_threshold) {
    let variance = max(variance_scale, 0.0) * (dot(du, du) + dot(dv, dv));
    return min(2.0 * variance, max(max_threshold, 0.0));
}
// @uniform_control_flow
float sgl_geometric_normal_variance_params(float3 unit_normal, float variance_scale, float max_threshold) {
    return sgl_geometric_normal_variance_explicit(ddx(unit_normal),ddy(unit_normal),variance_scale,max_threshold);
}
// @uniform_control_flow Filament defaults: variance_scale = 0.15, max_threshold = 0.2.
float sgl_geometric_normal_variance(float3 unit_normal) {
    return sgl_geometric_normal_variance_params(unit_normal, 0.15, 0.2);
}
float pbr_kernel_roughness(float3 normal) { return sgl_geometric_normal_variance(normal); }
// `raw_tangent_normal` MUST be unnormalized `texel.xyz * 2.0 - 1.0` BEFORE applying `normal_scale`.
float sgl_toksvig_variance(float3 raw_tangent_normal, float normal_scale) {
    let len = clamp(length(raw_tangent_normal), 0.01, 1.0);
    let shortfall = min(1.0 - len, 2.0 * max(SGL_TOKSVIG_LENGTH_FLOOR - len, 0.0));
    return min(2.0 * normal_scale * normal_scale * shortfall / len, SGL_TOKSVIG_MAX_VARIANCE);
}
float pbr_toksvig_variance(float3 raw, float scale) { return sgl_toksvig_variance(raw, scale); }
float sgl_filter_roughness(float perceptual_roughness, float normal_variance) {
    let perceptual = clamp(perceptual_roughness, SGL_MIN_PERCEPTUAL_ROUGHNESS, 1.0);
    let alpha = perceptual * perceptual;
    let alpha2 = saturate(alpha * alpha + max(normal_variance, 0.0));
    return sqrt(sqrt(alpha2));
}
float pbr_filtered_roughness(float rough, float kernel_roughness) {
    return sgl_filter_roughness(rough, kernel_roughness);
}
// Analytic sub-pixel variance for a procedural normal wave of spatial frequency `wave_freq_rad_per_m`
// and slope amplitude `slope_amplitude` over world-space pixel footprint `pixel_footprint_m`.
float sgl_procedural_wave_variance(float pixel_footprint_m, float wave_freq_rad_per_m, float slope_amplitude) {
    let phase_span = max(pixel_footprint_m * wave_freq_rad_per_m, 0.0);
    // Integral of unresolved wave slope variance (1 - sinc^2(phase_span / 2)) * slope^2.
    let unresolved = saturate(phase_span * phase_span * (1.0 / 12.0));
    return min(slope_amplitude * slope_amplitude * unresolved, SGL_TOKSVIG_MAX_VARIANCE);
}
// @uniform_control_flow
float sgl_filter_water_roughness(
    float base_roughness, float3 world_normal, float extra_variance, float max_perceptual_roughness
) {
    let geom = sgl_geometric_normal_variance_params(world_normal, 0.15, 0.12);
    let filtered = sgl_filter_roughness(base_roughness, geom + max(extra_variance, 0.0));
    return min(filtered, clamp(max_perceptual_roughness, SGL_MIN_PERCEPTUAL_ROUGHNESS, 1.0));
}
