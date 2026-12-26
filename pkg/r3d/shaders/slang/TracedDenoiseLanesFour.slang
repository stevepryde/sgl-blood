// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The ray-traced shadow denoiser's lanes (denoise.rs `Shape`): the slots
// of a word one invocation of AMD's port filters
// (ffx_denoiser_shadows_*.wgsl), a lane each of its values. Four here: the
// word's four slots, a texel's channels.
// traced_denoise_lanes_one.wgsl holds the other count; a program takes
// one of them.
typedef float4 FfxDnsrFloat;
typedef uint4 FfxDnsrUint;
typedef bool4 FfxDnsrBool;
// Each lane's bit in a word of the group's votes.
static const FfxDnsrUint FFX_DNSR_LANE_BITS=uint4(1u,2u,4u,8u);
bool ffx_dnsr_all(FfxDnsrBool lanes) {
 return all(lanes);
}
uint ffx_dnsr_or(FfxDnsrUint lanes) {
 return lanes.x|lanes.y|lanes.z|lanes.w;
}
// The lanes from a texel's channels, the word's slot s in channel s.
FfxDnsrUint ffx_dnsr_uint(uint4 texel) {
 return texel;
}
FfxDnsrFloat ffx_dnsr_float(float4 texel) {
 return texel;
}
FfxDnsrBool ffx_dnsr_bool(bool4 texel) {
 return texel;
}
// A texel's channels from the lanes.
uint4 ffx_dnsr_uint_texel(FfxDnsrUint lanes) {
 return lanes;
}
float4 ffx_dnsr_float_texel(FfxDnsrFloat lanes) {
 return lanes;
}
uint ffx_dnsr_bool_bits(FfxDnsrBool lanes) {
 return ffx_dnsr_or(select(lanes, FFX_DNSR_LANE_BITS, uint4(0u)));
}
FfxDnsrBool ffx_dnsr_bits_bool(uint bits) {
 return (uint4(bits)&FFX_DNSR_LANE_BITS)!=uint4(0u);
}
static const uint FFX_DNSR_LANE_COUNT=4u;
FfxDnsrUint ffx_dnsr_pack_scratch(FfxDnsrFloat mean,FfxDnsrFloat variance) {
 return uint4(
  packHalf2(float2(mean.x,variance.x)),
  packHalf2(float2(mean.y,variance.y)),
  packHalf2(float2(mean.z,variance.z)),
  packHalf2(float2(mean.w,variance.w)));
}
FfxDnsrFloat ffx_dnsr_unpack_mean(FfxDnsrUint words) {
 return float4(
  unpackHalf2(words.x).x,
  unpackHalf2(words.y).x,
  unpackHalf2(words.z).x,
  unpackHalf2(words.w).x);
}
FfxDnsrFloat ffx_dnsr_unpack_variance(FfxDnsrUint words) {
 return float4(
  unpackHalf2(words.x).y,
  unpackHalf2(words.y).y,
  unpackHalf2(words.z).y,
  unpackHalf2(words.w).y);
}
