// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/fullscreen.slang>
#include "FullscreenVs.slang"
#include "MipFootprint.slang"

// The mip chain stage (stages/mip_chains.rs): one level of a decoded
// image's texture, drawn from the level above it (`above`) by the
// full-screen triangle (fullscreen_vs). A texel is the mean of the texels
// of the level above that it covers, weighted by the area it covers of each
// (the architecture's Material mip chains): a 2x2 box where that level is
// twice this one's size, the filter three.js r187
// (WebGPUTexturePassUtils.js, generateMipmaps) and Filament ef1a133
// (WebGPURenderPassMipmapGenerator.cpp) take with one bilinear tap, and
// along an axis of odd size the three texels its footprint spans, which
// their tap leaves part of out. The texels are loaded and weighed here, so
// the result depends on no sampler's filtering precision. A colour
// texture's view decodes sRGB on load and its target encodes on store, so
// colour is averaged in linear light; a data texture's is averaged as
// stored. content/images/mips.rs (`footprint`) is the same rule for the CPU.
// One pass draws a level of up to four textures of one size and format,
// each from its own level above, into four colour targets (WebGPU's
// default 32 bytes a sample, at 8 an RGBA8 target): a render pass is the
// costly unit on a tiled GPU's driver.
[[vk::binding(0, 0)]] Texture2D<float4> above_0;
[[vk::binding(1, 0)]] Texture2D<float4> above_1;
[[vk::binding(2, 0)]] Texture2D<float4> above_2;
[[vk::binding(3, 0)]] Texture2D<float4> above_3;

// Row `row` of the level `above` under `columns`. A texel with no share is
// not loaded: the second where the axis is one texel long, the third where
// it is even, so a level of even sides loads four texels, not nine. Which
// taps hold a share depends on the level's size alone, so every invocation
// of a draw takes the same branches. Adding a share of zero added nothing,
// so a texel's value is the one all nine loads gave.
float4 mip_row(Texture2D<float4> above,MipFootprint columns,uint row) {
 var sum=columns.shares.x*above[uint2(columns.first,row)];
 if (columns.shares.y>0.) {
  sum+=columns.shares.y*above[uint2(columns.first+1u,row)];
 }
 if (columns.shares.z>0.) {
  sum+=columns.shares.z*above[uint2(columns.first+2u,row)];
 }
 return sum;
}

// Texel `at` of the level below `above`. Every texel a share names lies
// inside the level above (`mip_footprint`).
float4 mip_texel(Texture2D<float4> above,uint2 at) {
 let size=textureDimensions(above);
 let columns=mip_footprint(at.x,size.x);
 let rows=mip_footprint(at.y,size.y);
 var sum=rows.shares.x*mip_row(above,columns,rows.first);
 if (rows.shares.y>0.) {
  sum+=rows.shares.y*mip_row(above,columns,rows.first+1u);
 }
 if (rows.shares.z>0.) {
  sum+=rows.shares.z*mip_row(above,columns,rows.first+2u);
 }
 return sum;
}

// One texture's level, from above_0.
[shader("fragment")]
float4 mip_chain_fs(float4 position : SV_Position) : SV_Target0 {
 return mip_texel(above_0,uint2(position.xy));
}

// Four textures' levels, each from its own level above.
struct MipChainBatch {
 float4 level_0 : SV_Target0;
 float4 level_1 : SV_Target1;
 float4 level_2 : SV_Target2;
 float4 level_3 : SV_Target3;
};
[shader("fragment")]
MipChainBatch mip_chain_batch_fs(float4 position : SV_Position) {
 let at=uint2(position.xy);
 return MipChainBatch(
  mip_texel(above_0,at),mip_texel(above_1,at),mip_texel(above_2,at),mip_texel(above_3,at));
}
