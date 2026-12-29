// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The blended pipelines' group 3 bindings of the Extended binding tier
// alone, beside bind_blended.wgsl's: the transparent stage's mipmapped copy
// of the composed frame, which transmitted light samples
// (transmission_extended.wgsl), the opaque depth and the volume layers.
// Rust layout: shading::bind::blended.
[[vk::binding(3, 3)]] Texture2D<float4> blended_transmission;
// The opaque depth, which the blended draws test without writing it: the
// scene depth a game's shader reads (shader_scene_depth.wgsl).
[[vk::binding(4, 3)]] DepthTexture2D blended_scene_depth;
// The transparent stage's volume layers (stages/transparent/volumes.rs),
// each the depth of the nearest faces of the blended materials whose shader
// reads its volume path, 0 where there is none, whatever opaque surface
// lies in front: front faces (entry), back faces (exit), and back faces
// behind the exit layer's (second exit); the opaque depth in their place
// where BlendedTrace.volumes is 0. A game's shader reads them through
// scene_volume_path. The second exit pass also reads the exit layer.
[[vk::binding(5, 3)]] DepthTexture2D blended_volume_entry;
[[vk::binding(6, 3)]] DepthTexture2D blended_volume_exit;
[[vk::binding(7, 3)]] DepthTexture2D blended_volume_second_exit;
// Half-rate diffuse transport for the nearest transmitting reflector.
#if defined(SGL_NATIVE_SPIRV)
[[vk::binding(10, 3)]] [format("rgba16f")] RWTexture2D<float4> blended_bounce;
#elif defined(SGL_WGSL)
// Slang lacks read-only storage textures. The packer restores the host view.
[[vk::binding(10, 3)]] RWTexture2D<float4> blended_bounce;
#else
[[vk::binding(10, 3)]] Texture2D<float4> blended_bounce;
#endif
