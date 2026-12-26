// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once

// The ray-traced shadow denoiser's lanes (traced_denoise_lanes_four.wgsl):
// one here, the word's first slot, a texel's first channel, the others
// zero; AMD's port then runs as upstream, a light an invocation.
typedef float FfxDnsrFloat;
typedef uint FfxDnsrUint;
typedef bool FfxDnsrBool;
static const FfxDnsrUint FFX_DNSR_LANE_BITS=1u;
bool ffx_dnsr_all(FfxDnsrBool lanes) {
 return lanes;
}
uint ffx_dnsr_or(FfxDnsrUint lanes) {
 return lanes;
}
FfxDnsrUint ffx_dnsr_uint(uint4 texel) {
 return texel.x;
}
FfxDnsrFloat ffx_dnsr_float(float4 texel) {
 return texel.x;
}
FfxDnsrBool ffx_dnsr_bool(bool4 texel) {
 return texel.x;
}
uint4 ffx_dnsr_uint_texel(FfxDnsrUint lanes) {
 return uint4(lanes,0u,0u,0u);
}
float4 ffx_dnsr_float_texel(FfxDnsrFloat lanes) {
 return float4(lanes,0.,0.,0.);
}
uint ffx_dnsr_bool_bits(FfxDnsrBool lanes) {
 return uint(lanes);
}
FfxDnsrBool ffx_dnsr_bits_bool(uint bits) {
 return (bits&1u)!=0u;
}
static const uint FFX_DNSR_LANE_COUNT=1u;
FfxDnsrUint ffx_dnsr_pack_scratch(FfxDnsrFloat mean,FfxDnsrFloat variance) {
 return packHalf2(float2(mean,variance));
}
FfxDnsrFloat ffx_dnsr_unpack_mean(FfxDnsrUint word) {
 return unpackHalf2(word).x;
}
FfxDnsrFloat ffx_dnsr_unpack_variance(FfxDnsrUint word) {
 return unpackHalf2(word).y;
}
