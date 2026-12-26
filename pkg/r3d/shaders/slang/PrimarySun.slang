// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The view's first active directional light (shading::uniforms::PrimarySunUniform),
// composed into both Frame (uniforms.wgsl) and HdrEffectFrame (hdr_effect_pass.wgsl).
struct PrimarySun {
 // Unit world-space direction toward the light; zero with no active light.
 float3 sun_dir;
 // Linear RGB normal-incidence illuminance (color * illuminance, after
 // atmospheric transmission under a procedural sky); zero with no active light.
 float3 sun_color;
};
