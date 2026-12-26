// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// sRGB's transfer function (IEC 61966-2-1), each way. shading::srgb encodes
// and decodes on the CPU.
// The linear colour of sRGB-encoded `value`.
float3 srgb_to_linear(float3 value) {
 return select(value<=float3(.04045), value/12.92, pow((value+float3(.055))/1.055,float3(2.4)));
}
// The sRGB encoding of linear `value`, at least 0.
float3 linear_to_srgb(float3 value) {
 return select(value<=float3(.0031308), value*12.92, 1.055*pow(value,float3(1./2.4))-.055);
}
