// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 0 of the backdrop, additive effects and mist: view and frame data, the
// frame's backdrop (its environment map's panorama or, with FRAME_BACKDROP_SKY,
// the view's procedural sky-view table) and PMREM atlas, and its fog volume.
// Rust layout: shading::bind::unlit.
[[vk::binding(0, 0)]] ConstantBuffer<View> view;
[[vk::binding(1, 0)]] ConstantBuffer<Frame> frame;
[[vk::binding(3, 0)]] Texture2D<float4> backdrop_map;
[[vk::binding(5, 0)]] Texture2DArray<float4> environment_map;
[[vk::binding(7, 0)]] SamplerState environment_sampler;

[[vk::binding(27, 0)]] Texture3D<float4> fog_volume;
[[vk::binding(28, 0)]] SamplerState fog_sampler;
