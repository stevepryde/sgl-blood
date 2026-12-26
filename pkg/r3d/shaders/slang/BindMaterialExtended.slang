// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 2's maps of the Extended binding tier alone, beside
// bind_material.wgsl's (shading::bind::group2::MAP_BINDINGS). Bindings 9 and
// 10 are reserved for #243's maps.
[[vk::binding(8, 2)]] Texture2D<float4> anisotropy_map;
// KHR_materials_transmission's map (red) and KHR_materials_volume's
// thickness map (green).
[[vk::binding(9, 2)]] Texture2D<float4> transmission_map;
[[vk::binding(10, 2)]] Texture2D<float4> thickness_map;
[[vk::binding(11, 2)]] Texture2D<float4> clearcoat_map;
[[vk::binding(12, 2)]] Texture2D<float4> coat_roughness_map;
[[vk::binding(13, 2)]] Texture2D<float4> coat_normal_map;
[[vk::binding(14, 2)]] Texture2D<float4> iridescence_map;
[[vk::binding(15, 2)]] Texture2D<float4> iridescence_thickness_map;
[[vk::binding(16, 2)]] Texture2D<float4> sheen_color_map;
[[vk::binding(17, 2)]] Texture2D<float4> sheen_roughness_map;
[[vk::binding(18, 2)]] Texture2D<float4> diffuse_transmission_map;
[[vk::binding(19, 2)]] Texture2D<float4> diffuse_transmission_color_map;
// An occlusion map of its own (glTF's occlusionTexture, red), where it is
// not the metallic-roughness map, and KHR_materials_specular's specular
// (alpha) and specular colour (RGB) maps.
[[vk::binding(22, 2)]] Texture2D<float4> occlusion_map;
[[vk::binding(23, 2)]] Texture2D<float4> specular_map;
[[vk::binding(24, 2)]] Texture2D<float4> specular_color_map;
