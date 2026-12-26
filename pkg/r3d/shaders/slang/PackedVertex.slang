// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The scene's packed vertex (the architecture's Vertex encoding): seven words
// in the ray source. Rust owner and encoder: shading::packed_vertex. A
// reader loads the words and decodes them here: the position is three f32;
// each 16-bit pair holds its first value in the low half.
//
// The UVs and colour decode as Godot b130438's
// _unpack_vertex_attributes does (MIT, see LICENSE-godot.txt;
// servers/rendering/renderer_rd/shaders/forward_clustered/scene_forward_clustered.glsl);
// the tangent frame as Filament ef1a133's toTangentFrame does
// (shaders/src/common_math.glsl 159-174; Apache-2.0, see
// LICENSE-filament.txt), from its three smallest components and the index
// of the largest (D-180).
static const uint PACKED_VERTEX_WORDS=7u;
static const uint PACKED_VERTEX_POSITION=0u;
static const uint PACKED_VERTEX_FRAME=3u;
static const uint PACKED_VERTEX_FRAME_HANDED=4u;

// A vertex's frame: its normal, and its tangent with the bitangent's
// handedness in w (bitangent = cross(normal, tangent) * w).
struct PackedFrame {
 float3 normal;
 float4 tangent;
};
// A kept component of a frame's quaternion: 15 bits across +-1/sqrt(2),
// the range of any component but the largest.
float packed_vertex_frame_component(uint bits) {
 return (float(bits&0x7fffu)*(2./32767.)-1.)*0.70710678118654752;
}
// The frame of a vertex's `frame` and `frame_handed` words: the unit
// quaternion whose rotation's columns are its tangent, bitangent and normal,
// its largest component, left out and positive, rebuilt as the one that
// makes it unit; the handedness is bit 15 of `frame_handed`. Products and
// one square root, no sine or cosine.
PackedFrame packed_vertex_frame(uint frame,uint frame_handed) {
 let kept=float3(packed_vertex_frame_component(frame),packed_vertex_frame_component(frame>>15u),packed_vertex_frame_component(frame_handed));
 let largest=sqrt(max(1.-dot(kept,kept),0.));
 let at=frame>>30u;
 var q=float4(kept,largest);
 if (at==0u) {
  q=float4(largest,kept);
 } else if (at==1u) {
  q=float4(kept.x,largest,kept.yz);
 } else if (at==2u) {
  q=float4(kept.xy,largest,kept.z);
 }
 let normal=float3(0.,0.,1.)+float3(2.,-2.,-2.)*q.x*q.zwx+float3(2.,2.,-2.)*q.y*q.wzy;
 let tangent=float3(1.,0.,0.)+float3(-2.,2.,-2.)*q.y*q.yxw+float3(-2.,2.,2.)*q.z*q.zwx;
 return PackedFrame(normal,float4(tangent,select((frame_handed&0x8000u)!=0u, 1., -1.)));
}
// The UV of `uv` across its mesh's rectangle `rect` (min in xy, extent in
// zw).

// The linear colour and alpha of `color`, whose colour is sRGB-encoded.
