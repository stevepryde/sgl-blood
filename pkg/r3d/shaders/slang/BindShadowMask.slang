// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 3 of the opaque stage's lighting pass while ray-traced shadows run
// (the architecture's Ray-traced shadows), which the opaque stage binds
// from what the ray-traced shadow stage lends it: the shadow mask, each
// slot's visibility at each full-resolution pixel, and the slot table.
// Its numbers stay clear of the blended group 3's, which the same program
// declares. Rust layout: shading::bind::shadow_mask.
[[vk::binding(8, 3)]] Texture2DArray<float4> shadow_mask;
[[vk::binding(9, 3)]] ConstantBuffer<ShadowMaskSlots> shadow_mask_slots;
