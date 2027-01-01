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
static const uint SGL_AMBIENT_VISIBILITY_NO_BENT=0x800000u;

// `visibility` and a unit `bent` normal, or none where `bent` is 0.
uint sgl_ambient_visibility_encode(float visibility,float3 bent) {
 let level=uint(saturate(visibility)*65535.+.5);
 if (dot(bent,bent)<=0.) {
  return level|SGL_AMBIENT_VISIBILITY_NO_BENT;
 }
 return level|(pack4x8snorm(float4(sgl_octahedral_encode(bent),0.,0.))<<16u);
}
// A word's visibility in x and its bent normal in yzw, 0 where none.
float4 sgl_ambient_visibility_decode(uint word) {
 let visibility=float(word&0xffffu)/65535.;
 if ((word&0xff0000u)==SGL_AMBIENT_VISIBILITY_NO_BENT) {
  return float4(visibility,0.,0.,0.);
 }
 return float4(visibility,sgl_octahedral_decode(unpack4x8snorm(word>>16u).xy));
}

// DiligentFX relative-depth Gaussian on both tangent planes.
// Dot products are invariant under the view rotation.
static const float SGL_BILATERAL_DEPTH_EXP2_SCALE= -1.4426950408889634 / (2.0 * 0.0075 * 0.0075);
float sgl_bilateral_weight(float spatial,float3 delta,float inv_z,float3 n,float3 ni) {
    let nd = max(0.0, dot(n, ni));
    if (nd <= 0.0) {
        return 0.0;
    }
    let plane_dist = max(abs(dot(n, delta)), abs(dot(ni, delta)));
    let rel = plane_dist * inv_z;
    let w_depth = exp2(rel * rel * SGL_BILATERAL_DEPTH_EXP2_SCALE);
    let nd2 = nd * nd;
    return spatial * w_depth * (nd2 * nd2);
}

static const uint SGL_AMBIENT_VISIBILITY_OPEN = 0x0080ffffu;
static const uint AMBIENT_VISIBILITY_OPEN = SGL_AMBIENT_VISIBILITY_OPEN;
static const uint AMBIENT_VISIBILITY_NO_BENT = SGL_AMBIENT_VISIBILITY_NO_BENT;
static const float HALF_DEPTH_EXP2_SCALE = SGL_BILATERAL_DEPTH_EXP2_SCALE;
typedef float4 SglAmbientVisibility;
typedef SglAmbientVisibility AmbientVisibility;
uint ambient_visibility_encode(float v, float3 n) { return sgl_ambient_visibility_encode(v,n); }
float4 ambient_visibility_decode(uint word) { return sgl_ambient_visibility_decode(word); }
float bilateral_weight(float spatial,float3 delta,float inv_z,float3 n,float3 ni) {
    return sgl_bilateral_weight(spatial,delta,inv_z,n,ni);
}
