// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>
// The frame's ambient visibility word (view/targets.rs
// AMBIENT_VISIBILITY_FORMAT, R32Uint), which the opaque stage's ambient
// occlusion accumulates and source completion and composition read:
// bits 0..15 the visibility, 0 to 1 in unorm16, which the accumulation's
// running mean needs to follow one 8-bit step of its input at its rate;
// bits 16..31 XeGTAO's world-space unit bent normal, octahedral
// (octahedral.wgsl), snorm8 each coordinate, x in bits 16..23, as
// XeGTAO_EncodeVisibilityBentNormal keeps it in 8 bits an axis (D-178).
// A coordinate is never snorm8's -128 (pack4x8snorm writes -127 to 127),
// so 0x80 in x marks none: the sky, a degenerate sum, or `AMBIENT_VISIBILITY_OPEN`
// when a view runs no ambient occlusion.
static const uint AMBIENT_VISIBILITY_NO_BENT=0x800000u;

// `visibility` and a unit `bent` normal, or none where `bent` is 0.
uint ambient_visibility_encode(float visibility,float3 bent) {
 let level=uint(saturate(visibility)*65535.+.5);
 if (dot(bent,bent)<=0.) {
  return level|AMBIENT_VISIBILITY_NO_BENT;
 }
 return level|(pack4x8snorm(float4(octahedral_encode(bent),0.,0.))<<16u);
}
// A word's visibility in x and its bent normal in yzw, 0 where none.
float4 ambient_visibility_decode(uint word) {
 let visibility=float(word&0xffffu)/65535.;
 if ((word&0xff0000u)==AMBIENT_VISIBILITY_NO_BENT) {
  return float4(visibility,0.,0.,0.);
 }
 return float4(visibility,octahedral_decode(unpack4x8snorm(word>>16u).xy));
}
