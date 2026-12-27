// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
static const uint PACKED_VERTEX_UV=5u;
static const uint PACKED_VERTEX_COLOR=6u;
// The UV of `uv` across its mesh's rectangle `rect` (min in xy, extent in
// zw).
float2 packed_vertex_uv(uint uv,float4 rect) {
 return rect.xy+unpack2x16unorm(uv)*rect.zw;
}
// The linear colour and alpha of `color`, whose colour is sRGB-encoded.
float4 packed_vertex_color(uint color) {
 let encoded=unpack4x8unorm(color);
 return float4(srgb_to_linear(encoded.rgb),encoded.a);
}

float4 unpack4x8unorm(uint word) {
 return float4((uint4(word) >> uint4(0,8,16,24)) & 255u)/255.;
}
float2 unpack2x16unorm(uint word) {
 return float2(word & 65535u,word >> 16u)/65535.;
}
float2 unpack2x16snorm(uint word) {
 return max(float2(int2(word<<16u,word)>>16)/32767.,-1.);
}
float4 quantizeToF16(float4 v) {
#ifdef SGL_NATIVE_SPIRV
 return float4(unpackHalf2(packHalf2(v.xy)),unpackHalf2(packHalf2(v.zw)));
#else
 return f16tof32(f32tof16(v));
#endif
}
