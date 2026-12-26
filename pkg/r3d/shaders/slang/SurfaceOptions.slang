// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Diagnostic layer switches and shared material feature overrides of surface
// shading, set per pipeline; default true outside specialized pipelines.
[[vk::constant_id(118)]] const bool instance_emission_enabled = true;
[[vk::constant_id(119)]] const bool normal_maps_enabled = true;
[[vk::constant_id(120)]] const bool bump_maps_enabled = true;
// Whether the scene holds a clearcoat material or `may_coat` custom shader
// (`LitConstants::clearcoat`). Shared by raster material sampling (including
// masked casters, which leave the default true) and lit/ray shading.
[[vk::constant_id(121)]] const bool clearcoat_enabled = true;
