// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 0 of lit scene geometry: view and frame data, lights, decals,
// shadows, environment, probes, lookup tables and fog.
// Rust layout in shading::bind::lit.
[[vk::binding(0, 0)]] ConstantBuffer<View> view;
[[vk::binding(1, 0)]] ConstantBuffer<Frame> frame;
[[vk::binding(2, 0)]] SamplerComparisonState shadow_sampler;
// The frame's environment PMREM atlas.
[[vk::binding(5, 0)]] Texture2DArray<float4> environment_map;
[[vk::binding(7, 0)]] SamplerState environment_sampler;
// The rectangle lights' GGX fit and the DFG table (lookup_tables.wgsl).
[[vk::binding(22, 0)]] Texture2DArray<float4> lookup_tables;
// The scene's lights, at their identities' indices (Scene::add_light).
[[vk::binding(10, 0)]] StructuredBuffer<Light> lights;
// The view's clusters: which lights and decals reach each part of it.
[[vk::binding(11, 0)]] StructuredBuffer<uint> clusters;
// The scene's decals, at their identities' indices (Scene::add_decal), the
// atlas their images are packed in, and the sampler that filters it.
[[vk::binding(25, 0)]] StructuredBuffer<Decal> decals;
[[vk::binding(23, 0)]] Texture2D<float4> decal_atlas;
[[vk::binding(24, 0)]] SamplerState decal_sampler;

// The local-light shadow atlas and where each light's shadow is in it.
// The camera binds the frame's atlas; probe captures and ray hits its static
// layers. One layer, so the shared filters take it.
[[vk::binding(15, 0)]] DepthTexture2DArray local_shadow_atlas;
[[vk::binding(16, 0)]] StructuredBuffer<LocalShadow> local_shadows;
[[vk::binding(17, 0)]] DepthTexture2DArray directional_shadow_map;
