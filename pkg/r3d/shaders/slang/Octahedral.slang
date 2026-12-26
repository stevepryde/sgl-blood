// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Octahedral unit-vector encoding from Bevy b56fc29d3016e641754765244b5ba3f9cc504671,
// crates/bevy_pbr/src/render/utils.wgsl (MIT, see LICENSE-bevy.txt).
// Modified: signed coordinates for float storage (no UNORM remap),
// octahedral_decode_signed, clamp in place of saturate. The G-buffer's
// normals and tangents (gbuffer.wgsl) and the ambient visibility's bent
// normal (ambient_visibility.wgsl) take it.
// Cigolle et al. 2014, "A Survey of Efficient Representations for Independent
// Unit Vectors", https://jcgt.org/published/0003/02/01/paper.pdf.
float2 octahedral_encode(float3 v) {
 let n=v/(abs(v.x)+abs(v.y)+abs(v.z));
 let wrap=(1.-abs(n.yx))*select(n.xy>float2(0.), float2(1.), float2(-1.));
 return select(n.z>=0., n.xy, wrap);
}
float3 octahedral_decode(float2 v) {
 var n=float3(v,1.-abs(v.x)-abs(v.y));
 let t=clamp(-n.z,0.,1.);
 n=float3(n.xy+select(n.xy>=float2(0.), float2(-t), float2(t)),n.z);
 return normalize(n);
}
