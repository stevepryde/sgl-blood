// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>
#ifdef SINGLE_LANE
#include "TracedDenoiseLanesOne.slang"
#else
#include "TracedDenoiseLanesFour.slang"
#endif
#include "FfxDenoiserShadowsUtil.slang"
#include "FfxDenoiserShadowsFilter.slang"
#include "ShadowMaskSlots.slang"
#include "TracedShadowsCommon.slang"
#include "TracedDenoiseCommon.slang"

// The ray-traced shadow stage's denoiser, its filter passes (the
// architecture's Ray-traced shadows): AMD's edge-stopping filter over one
// word's slots (`denoise_word`), in one invocation, a slot a lane of the
// program's lanes (traced_denoise_lanes_*.wgsl), at step `filter_step`
// (1, 2 and then 4, denoise.rs `Shape`). Each pass but the last keeps its
// result for the next, and the first's for the next frame's tile
// classification; the last (`filter_final`) recovers some of the contrast
// the filtering took and writes the word's denoised visibility. Group 0 is
// the pass's own, a chain's targets and word.
//
// Ports Wicked Engine 2ff1d9e's rtshadow_denoise_filterCS.hlsl (MIT,
// ../../LICENSE-wicked.txt): the callbacks AMD's
// ffx_denoiser_shadows_filter.h takes, its depth similarity's sigma of 1,
// and the last pass's contrast recovery (79–82). Changed at the port
// boundary: the slots in one invocation, a slot a lane of the port's
// values (ffx_denoiser_shadows_filter.wgsl), where Wicked dispatches each
// light, so the metadata, input and history hold the four slots in one
// texel's channels, a lane's its own; the step a pipeline constant, where
// Wicked pushes it; a workgroup a group the tile classification listed,
// one with a lane that is not cleared, dispatched indirectly over its list
// (traced_denoise_common.wgsl, #1079), where Wicked's passes cover the
// tracing resolution and skip the cleared tiles, whose values the tile
// classification writes for every pass here, so a listed group's
// neighbours read as they did;
// depth and normals the trace's copies at the tracing resolution
// (traced_denoise_common.wgsl): the depth linear already, so AMD's
// linearisation through the inverse projection is not applied, and a
// pixel the trace found nothing lit at reading as the sky, whose depth no
// receiver holds (TRACED_SKY_DEPTH); the tile's
// metadata read by the group's first thread and taken by every thread
// through workgroupUniformLoad, which synchronises the group, where each
// thread stored its own read of it to the group's memory at once; and the
// denoised visibility written as word `denoise_word` of the tracing pixel's
// four, slot 4w + s in byte s of word w, as the trace packs its words and
// the upsample reads them, where Wicked writes a channel a light.
[[vk::constant_id(0)]] const uint filter_step = 1u;
[[vk::constant_id(1)]] const bool filter_final = false;
// The tracing pixels' packed shading normals the trace writes.
[[vk::binding(1, 0)]] Texture2D<float4> denoise_normal;
[[vk::binding(2, 0)]] Texture2D<uint4> denoise_metadata;
[[vk::binding(3, 0)]] Texture2DArray<uint4> denoise_input;
[[vk::binding(4, 0)]] ConstantBuffer<TracedParams> traced;
[[vk::binding(5, 0)]] [format("r32ui")] WTexture2DArray<uint4> denoise_history;
[[vk::binding(6, 0)]] RWStructuredBuffer<uint> denoise_output;
// The tracing resolution's linear depth this frame, the sky's where the
// G-buffer drew nothing lit.
[[vk::binding(7, 0)]] Texture2D<float4> denoise_half_depth;
// The word of the slot table whose slots this chain filters.
[[vk::binding(8, 0)]] ConstantBuffer<uint> denoise_word;
// The groups the tile classification listed for the passes
// (traced_denoise_common.wgsl).
[[vk::binding(9, 0)]] StructuredBuffer<uint> denoise_filter_tiles;

// The group's tile metadata, which its first thread reads for all of it
// (FFX_DNSR_Shadows_ReadTileMetaData).
groupshared uint4 denoise_tile_meta_data;

uint2 FFX_DNSR_Shadows_GetBufferDimensions() {
 return uint2(traced.reduced.xy);
}
float2 FFX_DNSR_Shadows_GetInvBufferDimensions() {
 return traced.reduced.zw;
}
float FFX_DNSR_Shadows_GetDepthSimilaritySigma() {
 return 1.;
}

// Linear, the sky's for the sky and unlit pixels.
// `p` is already clamped to `[0, reduced - 1]` by `FFX_DNSR_Shadows_LoadTexel`.
float FFX_DNSR_Shadows_ReadDepth(int2 p) {
 return denoise_half_depth[p].x;
}
float3 FFX_DNSR_Shadows_ReadNormals(int2 p) {
 return denoise_normal[p].xyz;
}

// Whether the pixel of linear depth `depth` (FFX_DNSR_Shadows_ReadDepth)
// receives shadows.
bool FFX_DNSR_Shadows_IsShadowReciever(float depth) {
 return traced_holds_receiver(depth);
}

// The lanes' mean and variance, packed as the scratch holds them
// (traced_denoise_common.wgsl), and unpacked.
FfxDnsrUint FFX_DNSR_Shadows_ReadInput(int2 p) {
 var words=uint4(denoise_input[uint3(p,0u)].x,0u,0u,0u);
 if (FFX_DNSR_LANE_COUNT>1u) {
  words.y=denoise_input[uint3(p,1u)].x;
  words.z=denoise_input[uint3(p,2u)].x;
  words.w=denoise_input[uint3(p,3u)].x;
 }
 return ffx_dnsr_uint(words);
}
FFX_DNSR_Shadows_Input FFX_DNSR_Shadows_UnpackInput(FfxDnsrUint packed) {
 let input=traced_denoise_unpack(packed);
 return FFX_DNSR_Shadows_Input(input.mean,input.variance);
}
FfxDnsrFloat FFX_DNSR_Shadows_UnpackVariance(FfxDnsrUint packed) {
 return ffx_dnsr_unpack_variance(packed);
}

// The metadata of the group's tile `gid`: the group's first thread `gtid`
// reads it into the group's memory, one writer, and every thread takes it
// from there, the load synchronising the group.
FfxDnsrUint FFX_DNSR_Shadows_ReadTileMetaData(uint2 gid,uint2 gtid) {
 if (all(gtid==uint2(0u))) {
  denoise_tile_meta_data=denoise_metadata[gid];
 }
 GroupMemoryBarrierWithGroupSync();
 let sharedValue = denoise_tile_meta_data;
 GroupMemoryBarrierWithGroupSync();
 return ffx_dnsr_uint(sharedValue);
}

// A workgroup is an entry of the word's list, in rows of TRACED_FILTER_ROW:
// the group it names, or nothing past the list's end, where the dispatch's
// last row runs on.
[shader("compute")]
[numthreads(8,8,1)]
void traced_denoise_filter(uint3 group : SV_GroupID,uint3 gtid : SV_GroupThreadID) {
 let entry=group.y*TRACED_FILTER_ROW+group.x;
 if (entry>=denoise_filter_tiles[denoise_word]) {
  return;
 }
 let listed=denoise_filter_tiles[traced_filter_entries(denoise_word)+entry];
 let gid=uint2(listed&0xffffu,listed>>16u);
 let did=gid*8u+gtid.xy;
 let filtered=FFX_DNSR_Shadows_FilterSoftShadowsPass(gid,gtid.xy,did,filter_step);
 if (!filter_final) {
  let packed=ffx_dnsr_uint_texel(traced_denoise_pack(filtered.mean,filtered.variance));
  denoise_history.Store(uint3(did,0u), uint4(packed.x,0u,0u,0u));
  if (FFX_DNSR_LANE_COUNT>1u) {
   denoise_history.Store(uint3(did,1u), uint4(packed.y,0u,0u,0u));
   denoise_history.Store(uint3(did,2u), uint4(packed.z,0u,0u,0u));
   denoise_history.Store(uint3(did,3u), uint4(packed.w,0u,0u,0u));
  }
 } else {
  // final pass:
  // Recover some of the contrast lost during denoising; skip pow when every
  // lane is already 0 or 1 (cleared, fully lit, or fully shadowed texels).
  let raw_mean=abs(filtered.mean);
  var mean=saturate(raw_mean);
  if (!ffx_dnsr_all((raw_mean<=FfxDnsrFloat(0.)) | (raw_mean>=FfxDnsrFloat(1.)))) {
   let shadow_remap=max(1.2-filtered.variance,FfxDnsrFloat(1.));
   mean=saturate(pow(raw_mean,shadow_remap));
  }
  let size=uint2(traced.reduced.xy);
  if (all(did<size)) {
   denoise_output[denoise_word*(size.x*size.y)+did.y*size.x+did.x]=traced_pack(ffx_dnsr_float_texel(mean));
  }
 }
}
