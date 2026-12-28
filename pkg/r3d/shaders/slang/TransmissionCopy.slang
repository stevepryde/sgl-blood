// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Dimensions.slang"
#include "Fullscreen.slang"
#include "FullscreenVs.slang"
#include "SceneColor.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"

// The transmission copy (stages/transparent/transmission.rs): the composed
// frame copied into its first level, a texel a texel, then each further
// level from the level above it, bilinearly at its texel centres, a 2x2 box
// where the level above is twice its size, as three.js r185's WebGPU
// backend builds a texture's mipmaps
// (src/renderers/webgpu/utils/WebGPUTexturePassUtils.js 49-120, 317-333;
// commit 2431a09f, MIT, see stages/post/smaa/LICENSE-three.txt). The first
// level is drawn with the full-screen triangle (fullscreen_vs) and reads
// the composed frame through finite_scene_color (shading/scene_color.wgsl),
// so every level is finite: a texel of +infinity would filter into infinity
// or NaN down the chain and make NaN of the light a transmissive surface
// blends into the frame.
//
// Changed (D-174): three.js draws each further level in a render pass of
// its own. Here one compute pass builds them, a dispatch writing up to four
// levels (WebGPU's default of four storage textures a stage), the first
// sampled and the rest reduced in workgroup memory as AMD's single-pass
// downsampler reduces its tiles (FidelityFX SDK d7531ae,
// sdk/include/FidelityFX/gpu/spd/ffx_spd.h, SpdDownsample; MIT, see
// ../../LICENSE-amd-spd.txt): a tile of the dispatch's first level, then its
// 2x2 means, level by level. A level joins the dispatch of the level above
// only where that level's sides are both even, where the 2x2 mean is the
// bilinear tap exactly and no tap crosses a tile; an odd side starts
// another dispatch, which samples the level above as three.js does
// (`transmission.rs`, `Levels::new`). A level the dispatch does not write
// binds a 1x1 stand-in of its own, which takes the stores.
[[vk::binding(0, 0)]] Texture2D<float4> source;
[[vk::binding(1, 0)]] SamplerState source_sampler;
[[vk::binding(2, 0)]] [format("rgba16f")] WTexture2D<float4> level_a;
[[vk::binding(3, 0)]] [format("rgba16f")] WTexture2D<float4> level_b;
[[vk::binding(4, 0)]] [format("rgba16f")] WTexture2D<float4> level_c;
[[vk::binding(5, 0)]] [format("rgba16f")] WTexture2D<float4> level_d;

// The first level: `source` is the composed frame.
[shader("fragment")]
float4 transmission_copy_fs(float4 position : SV_Position) : SV_Target0 {
 return finite_scene_color(source[int2(position.xy)]);
}

// A mirror needs both radiance and the fraction of the optical path
// after reflection. Store reciprocal clip W, which is affine across
// projected triangles. Cleared depth is sky at infinity, even with
// an oblique near plane. The same box filters reduce all four channels.
[[vk::binding(6, 0)]] DepthTexture2D mirror_depth;
[[vk::binding(7, 0)]] ConstantBuffer<View> mirror_camera;
[shader("fragment")]
float4 planar_copy_fs(float4 position : SV_Position) : SV_Target0 {
 let p=int2(position.xy);
 let z=mirror_depth[p];
 let ndc=position.xy/float2(textureDimensions(mirror_depth))*float2(2.,-2.)+float2(-1.,1.);
 let inv_w=mul(float4(ndc,z,1.),mirror_camera.inverse_view_projection).w;
 return float4(finite_scene_color(source[p]).rgb,select(z>0.,clamp(inv_w,0.,65504.),0.));
}

// A workgroup's tile of a dispatch's first level, a side: TRANSMISSION_TILE.
static const uint TRANSMISSION_TILE=8u;
// The tile, and its 2x2 means twice over.
groupshared float4 tile_8[8][8];
groupshared float4 tile_4[4][4];
groupshared float4 tile_2[2][2];

float4 mean_of_8(uint2 p) {
 let q=p*2u;
 return (tile_8[q.x][q.y]+tile_8[q.x+1u][q.y]+tile_8[q.x][q.y+1u]+tile_8[q.x+1u][q.y+1u])*.25;
}
float4 mean_of_4(uint2 p) {
 let q=p*2u;
 return (tile_4[q.x][q.y]+tile_4[q.x+1u][q.y]+tile_4[q.x][q.y+1u]+tile_4[q.x+1u][q.y+1u])*.25;
}
float4 mean_of_2() {
 return (tile_2[0][0]+tile_2[1][0]+tile_2[0][1]+tile_2[1][1])*.25;
}

// A dispatch: `source` is the level above level_a, which an invocation
// samples at its texel's centre, a workgroup 8x8 texels of level_a;
// level_b, level_c and level_d are the tile's means.
[shader("compute")]
[numthreads(8,8,1)]
void transmission_downsample_cs(uint3 group : SV_GroupID,uint3 local : SV_GroupThreadID) {
 let size=textureDimensions(level_a);
 let at=group.xy*TRANSMISSION_TILE+local.xy;
 let color=source.SampleLevel(source_sampler, (float2(at)+float2(.5))/float2(size), 0.);
 tile_8[local.x][local.y]=color;
 if (all(at<size)) {
  level_a.Store(at, color);
 }
 GroupMemoryBarrierWithGroupSync();
 if (all(local.xy<uint2(4u))) {
  let value=mean_of_8(local.xy);
  tile_4[local.x][local.y]=value;
  let texel=group.xy*4u+local.xy;
  if (all(texel<textureDimensions(level_b))) {
   level_b.Store(texel, value);
  }
 }
 GroupMemoryBarrierWithGroupSync();
 if (all(local.xy<uint2(2u))) {
  let value=mean_of_4(local.xy);
  tile_2[local.x][local.y]=value;
  let texel=group.xy*2u+local.xy;
  if (all(texel<textureDimensions(level_c))) {
   level_c.Store(texel, value);
  }
 }
 GroupMemoryBarrierWithGroupSync();
 if (all(local.xy==uint2(0u)) && all(group.xy<textureDimensions(level_d))) {
  level_d.Store(group.xy, mean_of_2());
 }
}
