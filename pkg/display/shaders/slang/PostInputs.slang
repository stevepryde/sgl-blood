// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// What every post pass binds as group 0, and their full-screen vertex.
struct Output {
 float4 position : SV_Position;
 float2 uv : TEXCOORD0;
};
// What the tone map's read of the scene mixes bloom in by (tone_map.wgsl
// hdr_scene), and local exposure's build alike: Bevy's blend constant of
// its last upsample, the share of the completed scene the bloom replaces,
// 0 in a frame without bloom.
struct BloomSettings {
 float composite_blend;
};
[[vk::binding(0, 0)]] Texture2D<float4> scene;
[[vk::binding(1, 0)]] Texture2D<float4> bloom;
[[vk::binding(2, 0)]] SamplerState linear_sampler;
[[vk::binding(3, 0)]] ConstantBuffer<BloomSettings> bloom_settings;
[shader("vertex")]
Output vs(uint id : SV_VertexID) {
 let p=fullscreen_corner(id);
 Output o = {};
 o.position=fullscreen_position(p);
 o.uv=float2(p.x,1.-p.y);
 return o;
}
