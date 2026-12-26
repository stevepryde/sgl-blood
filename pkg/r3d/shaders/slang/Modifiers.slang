// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Raster only. Rust mirror in shading::material.
struct MaterialModifiers {
 float scale;
 float strength;
 float fade_start;
 float fade_end;
 uint triplanar;
 float wetness;
 float porosity;
 uint padding;
};
[[vk::binding(25, 2)]] ConstantBuffer<MaterialModifiers> modifiers;
