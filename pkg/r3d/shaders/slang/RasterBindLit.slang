// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Installed baked specular probes, with their world grid. Probe captures,
// world-space ray hits and the camera's blended surfaces sample them for the
// environment specular of the surfaces they shade (surface.wgsl); the
// camera's opaque surfaces take theirs from source completion, which adds
// it from the G-buffer.
[[vk::binding(12, 0)]] TextureCubeArray<float4> baked;
[[vk::binding(13, 0)]] StructuredBuffer<uint> collection;
// The frame's fog volume (frame_fog.wgsl) and its sampler.
[[vk::binding(27, 0)]] Texture3D<float4> fog_volume;
[[vk::binding(28, 0)]] SamplerState fog_sampler;
[[vk::binding(30, 0)]] Texture3D<float4> light_grid;
// Dynamic GI atlas, or a stand-in when no cascades are active.
[[vk::binding(20, 0)]] SamplerState linear_sampler;
[[vk::binding(29, 0)]] Texture3D<float4> dynamic_gi_atlas;
