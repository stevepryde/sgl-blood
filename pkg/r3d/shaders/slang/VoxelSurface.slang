// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
struct VoxelSurface {
 uint albedo_opacity[VOXEL_FACES];
 uint emission[VOXEL_FACES];
 uint caster[2];
};
uint voxel_index(VoxelGiUniform g,uint c,uint3 p) {
 let q=(p+g.cascades[c].wrap_pad.xyz)%uint3(asuint(g.eye_n.w));
 return q.x+asuint(g.eye_n.w)*(q.y+asuint(g.eye_n.w)*(q.z+asuint(g.eye_n.w)*c));
}
// The torus retains up to six faces per cell. Each brick can occupy
// 48 groups of 64. The front of the list reserves two words per group
// for its logical base and physical range, rebuilt on each scroll.
static const uint GI_FACE_GROUP = 64u;
static const uint GI_BRICK_FACES = VOXEL_BRICK*VOXEL_BRICK*VOXEL_BRICK*VOXEL_FACES;
uint brick_index(VoxelGiUniform g,uint c,uint3 p) {
 let n=asuint(g.eye_n.w)/VOXEL_BRICK;
 let q=((p+g.cascades[c].wrap_pad.xyz)%uint3(asuint(g.eye_n.w)))/VOXEL_BRICK;
 return q.x+n*(q.y+n*(q.z+n*c));
}
uint face_start(VoxelGiUniform g,uint brick) {
 return 2u*asuint(g.eye_n.w)*asuint(g.eye_n.w)*asuint(g.eye_n.w)*g.count*VOXEL_FACES/GI_FACE_GROUP+brick*GI_BRICK_FACES;
}
uint pack_face(uint3 p) { return p.x|(p.y<<10u)|(p.z<<18u); }
// RGB9E5, shared exponent biased by 15 and nine fractional bits.
uint voxel_pack_hdr(float3 rgb) {
 let v=clamp(rgb,float3(0.),float3(65408.));
 let peak=max(v.x,max(v.y,v.z));
 var e=clamp(floor(log2(max(peak,exp2(-16.))))+16.,0.,31.);
 if (round_even(peak*exp2(24.-e))>=512.) { e=min(e+1.,31.); }
 let m=uint3(round_even(v*exp2(24.-e)));
 return m.x|(m.y<<9u)|(m.z<<18u)|(uint(e)<<27u);
}
float3 voxel_hdr(uint bits) {
 return float3(uint3(bits,bits>>9u,bits>>18u)&uint3(511u))*exp2(float(bits>>27u)-24.);
}

uint pack4x8unorm(float4 v) {
 uint4 b=uint4(floor(saturate(v)*255.+.5));
 return b.x|(b.y<<8u)|(b.z<<16u)|(b.w<<24u);
}
