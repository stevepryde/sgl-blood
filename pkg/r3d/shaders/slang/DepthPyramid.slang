// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>

// The camera's depth pyramid (stages/cull/pyramid.rs): R32Float levels,
// each texel the farthest depth (the minimum, in reversed-Z) of the
// opaque depth it covers, so a box nearer than a level's texels may be
// visible and one behind them is not.
//
// Ported from Bevy 9d12036 crates/bevy_core_pipeline/src/mip_generation/
// experimental/downsample_depth.wesl (MIT OR Apache-2.0, see
// ../../LICENSE-bevy.txt), itself based on AMD FidelityFX SPD v2.1
// (FidelityFX SDK d7531ae, sdk/include/FidelityFX/gpu/spd/ffx_spd.h,
// SpdDownsample 528; MIT, see ../../LICENSE-amd-spd.txt). Bevy's file carries
// no notice of its own; these are both. Kept: Bevy's single-sample depth
// path, its two passes of 256 invocations (mips 1-6 by 64x64 virtual texels
// a workgroup, then mips 7-12 from mip 6 by one workgroup), the virtual
// source scaled up to a power of two whose first level is the depth's size
// rounded down to one (load_mip_0), and the min reduction. Changed: the
// second pass reads mip 6 as a sampled texture of its own and the first
// writes it as storage, so neither wide pass binds more than six storage
// textures and no texture is read-write, and a four-storage-texture variant
// (`downsample_depth_first_four` / `downsample_depth_next_four`) writes at
// most four levels per pass so WebGPU's four-storage-texture floor runs
// occlusion culling too; the continuation passes clamp their loads of
// mip 6 to that level, which Bevy loads past where it is narrower than 64
// texels a side; the mip count travels in a uniform, not an immediate, so
// the browser runs it. Loops are bounded by constants
// (AR-12): four quadrants, then a fixed number of levels a pass.
#ifdef SGL_NATIVE_SPIRV
// A raw depth gather has no comparison reference. Keep it a regular
// sampled image so SPIRV-Cross emits GatherRed rather than GatherCmp.
[[vk::binding(0, 0)]] Texture2D<float4> mip_0;
#else
[[vk::binding(0, 0)]] DepthTexture2D mip_0;
#endif
[[vk::binding(1, 0)]] [format("r32f")] WTexture2D<float4> mip_1;
[[vk::binding(2, 0)]] [format("r32f")] WTexture2D<float4> mip_2;
[[vk::binding(3, 0)]] [format("r32f")] WTexture2D<float4> mip_3;
[[vk::binding(4, 0)]] [format("r32f")] WTexture2D<float4> mip_4;
[[vk::binding(5, 0)]] [format("r32f")] WTexture2D<float4> mip_5;
[[vk::binding(6, 0)]] [format("r32f")] WTexture2D<float4> mip_6;
[[vk::binding(7, 0)]] SamplerState depth_sampler;
[[vk::binding(8, 0)]] ConstantBuffer<PyramidConstants> constants;
[[vk::binding(9, 0)]] Texture2D<float4> mip_6_input;
[[vk::binding(10, 0)]] [format("r32f")] WTexture2D<float4> mip_7;
[[vk::binding(11, 0)]] [format("r32f")] WTexture2D<float4> mip_8;
[[vk::binding(12, 0)]] [format("r32f")] WTexture2D<float4> mip_9;
[[vk::binding(13, 0)]] [format("r32f")] WTexture2D<float4> mip_10;
[[vk::binding(14, 0)]] [format("r32f")] WTexture2D<float4> mip_11;
[[vk::binding(15, 0)]] [format("r32f")] WTexture2D<float4> mip_12;

// The pyramid's levels: mip_k is its level k - 1, written while k <= the
// count.
struct PyramidConstants {
 uint max_mip_level;
};

// SPD reduces the four quadrants held in v, each exactly once (AR-12).
static const uint PYRAMID_QUADRANTS=4u;
groupshared float intermediate_memory[16][16];

[shader("compute")]
[numthreads(256,1,1)]
void downsample_depth_first(uint3 workgroup_id : SV_GroupID,uint local_invocation_index : SV_GroupIndex) {
 let sub_xy=remap_for_wave_reduction(local_invocation_index%64u);
 let x=sub_xy.x+8u*((local_invocation_index>>6u)%2u);
 let y=sub_xy.y+8u*(local_invocation_index>>7u);
 downsample_mips_0_and_1(x,y,workgroup_id.xy,local_invocation_index);
 downsample_mips_2_to_5(x,y,workgroup_id.xy,local_invocation_index);
}

[shader("compute")]
[numthreads(256,1,1)]
void downsample_depth_second(uint local_invocation_index : SV_GroupIndex) {
 let sub_xy=remap_for_wave_reduction(local_invocation_index%64u);
 let x=sub_xy.x+8u*((local_invocation_index>>6u)%2u);
 let y=sub_xy.y+8u*(local_invocation_index>>7u);
 downsample_mips_6_and_7(x,y);
 downsample_mips_8_to_11(x,y,local_invocation_index);
}

// Four-storage-texture variant (WebGPU core limit of four writable storage
// textures per compute stage): writes mips 1-4 from the camera depth.
[shader("compute")]
[numthreads(256,1,1)]
void downsample_depth_first_four(uint3 workgroup_id : SV_GroupID,uint local_invocation_index : SV_GroupIndex) {
 let sub_xy=remap_for_wave_reduction(local_invocation_index%64u);
 let x=sub_xy.x+8u*((local_invocation_index>>6u)%2u);
 let y=sub_xy.y+8u*(local_invocation_index>>7u);
 downsample_mips_0_and_1(x,y,workgroup_id.xy,local_invocation_index);
 if (constants.max_mip_level<=2u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_2(x,y,workgroup_id.xy,local_invocation_index);
 if (constants.max_mip_level<=3u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_3(x,y,workgroup_id.xy,local_invocation_index);
}

// Four-storage-texture continuation pass: reads one sampled R32Float mip
// (mip_6_input) in 64x64 tiles per workgroup and writes 1..=4 coarser mips
// (mip_7..mip_10), where constants.max_mip_level holds the count for this pass.
[shader("compute")]
[numthreads(256,1,1)]
void downsample_depth_next_four(uint3 workgroup_id : SV_GroupID,uint local_invocation_index : SV_GroupIndex) {
 let sub_xy=remap_for_wave_reduction(local_invocation_index%64u);
 let x=sub_xy.x+8u*((local_invocation_index>>6u)%2u);
 let y=sub_xy.y+8u*(local_invocation_index>>7u);
 let wg=workgroup_id.xy;
 let in_base=wg*64u;
 let out1_base=wg*32u;
 float4 v = {};
 v[0]=reduce_load_mip_6(in_base+uint2(x*4u+0u,y*4u+0u));
 mip_7.Store(out1_base+uint2(x*2u+0u,y*2u+0u), float4(v[0]));
 v[1]=reduce_load_mip_6(in_base+uint2(x*4u+2u,y*4u+0u));
 mip_7.Store(out1_base+uint2(x*2u+1u,y*2u+0u), float4(v[1]));
 v[2]=reduce_load_mip_6(in_base+uint2(x*4u+0u,y*4u+2u));
 mip_7.Store(out1_base+uint2(x*2u+0u,y*2u+1u), float4(v[2]));
 v[3]=reduce_load_mip_6(in_base+uint2(x*4u+2u,y*4u+2u));
 mip_7.Store(out1_base+uint2(x*2u+1u,y*2u+1u), float4(v[3]));
 if (constants.max_mip_level<=1u) {
  return;
 }
 let vr=reduce_4(v);
 mip_8.Store(wg*16u+int2(x,y), float4(vr));
 intermediate_memory[x][y]=vr;
 if (constants.max_mip_level<=2u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 if (local_invocation_index<64u) {
  let v3=reduce_4(float4(
   intermediate_memory[x*2u+0u][y*2u+0u],
   intermediate_memory[x*2u+1u][y*2u+0u],
   intermediate_memory[x*2u+0u][y*2u+1u],
   intermediate_memory[x*2u+1u][y*2u+1u],
  ));
  mip_9.Store(wg*8u+int2(x,y), float4(v3));
  intermediate_memory[x*2u+y%2u][y*2u]=v3;
 }
 if (constants.max_mip_level<=3u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 if (local_invocation_index<16u) {
  let v4=reduce_4(float4(
   intermediate_memory[x*4u+0u+0u][y*4u+0u],
   intermediate_memory[x*4u+2u+0u][y*4u+0u],
   intermediate_memory[x*4u+0u+1u][y*4u+2u],
   intermediate_memory[x*4u+2u+1u][y*4u+2u],
  ));
  mip_10.Store(wg*4u+int2(x,y), float4(v4));
 }
}

void downsample_mips_0_and_1(uint x,uint y,uint2 workgroup_id,uint local_invocation_index) {
 float4 v = {};
 var tex=workgroup_id*64u+uint2(x*2u,y*2u);
 var pix=workgroup_id*32u+int2(x,y);
 v[0]=reduce_load_mip_0(tex);
 mip_1.Store(pix, float4(v[0]));
 tex=workgroup_id*64u+uint2(x*2u+32u,y*2u);
 pix=workgroup_id*32u+uint2(x+16u,y);
 v[1]=reduce_load_mip_0(tex);
 mip_1.Store(pix, float4(v[1]));
 tex=workgroup_id*64u+uint2(x*2u,y*2u+32u);
 pix=workgroup_id*32u+uint2(x,y+16u);
 v[2]=reduce_load_mip_0(tex);
 mip_1.Store(pix, float4(v[2]));
 tex=workgroup_id*64u+uint2(x*2u+32u,y*2u+32u);
 pix=workgroup_id*32u+uint2(x+16u,y+16u);
 v[3]=reduce_load_mip_0(tex);
 mip_1.Store(pix, float4(v[3]));
 if (constants.max_mip_level<=1u) {
  return;
 }
 for(var i=0u;i<PYRAMID_QUADRANTS;i++) {
  intermediate_memory[x][y]=v[i];
  GroupMemoryBarrierWithGroupSync();
  if (local_invocation_index<64u) {
   v[i]=reduce_4(float4(
    intermediate_memory[x*2u+0u][y*2u+0u],
    intermediate_memory[x*2u+1u][y*2u+0u],
    intermediate_memory[x*2u+0u][y*2u+1u],
    intermediate_memory[x*2u+1u][y*2u+1u],
   ));
   pix=workgroup_id*16u+uint2(x+(i%2u)*8u,y+(i/2u)*8u);
   mip_2.Store(pix, float4(v[i]));
  }
  GroupMemoryBarrierWithGroupSync();
 }
 if (local_invocation_index<64u) {
  intermediate_memory[x+0u][y+0u]=v[0];
  intermediate_memory[x+8u][y+0u]=v[1];
  intermediate_memory[x+0u][y+8u]=v[2];
  intermediate_memory[x+8u][y+8u]=v[3];
 }
}

void downsample_mips_2_to_5(uint x,uint y,uint2 workgroup_id,uint local_invocation_index) {
 if (constants.max_mip_level<=2u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_2(x,y,workgroup_id,local_invocation_index);
 if (constants.max_mip_level<=3u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_3(x,y,workgroup_id,local_invocation_index);
 if (constants.max_mip_level<=4u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_4(x,y,workgroup_id,local_invocation_index);
 if (constants.max_mip_level<=5u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_5(workgroup_id,local_invocation_index);
}

void downsample_mip_2(uint x,uint y,uint2 workgroup_id,uint local_invocation_index) {
 if (local_invocation_index<64u) {
  let v=reduce_4(float4(
   intermediate_memory[x*2u+0u][y*2u+0u],
   intermediate_memory[x*2u+1u][y*2u+0u],
   intermediate_memory[x*2u+0u][y*2u+1u],
   intermediate_memory[x*2u+1u][y*2u+1u],
  ));
  mip_3.Store(workgroup_id*8u+int2(x,y), float4(v));
  intermediate_memory[x*2u+y%2u][y*2u]=v;
 }
}

void downsample_mip_3(uint x,uint y,uint2 workgroup_id,uint local_invocation_index) {
 if (local_invocation_index<16u) {
  let v=reduce_4(float4(
   intermediate_memory[x*4u+0u+0u][y*4u+0u],
   intermediate_memory[x*4u+2u+0u][y*4u+0u],
   intermediate_memory[x*4u+0u+1u][y*4u+2u],
   intermediate_memory[x*4u+2u+1u][y*4u+2u],
  ));
  mip_4.Store(workgroup_id*4u+int2(x,y), float4(v));
  intermediate_memory[x*4u+y][y*4u]=v;
 }
}

void downsample_mip_4(uint x,uint y,uint2 workgroup_id,uint local_invocation_index) {
 if (local_invocation_index<4u) {
  let v=reduce_4(float4(
   intermediate_memory[x*8u+0u+0u+y*2u][y*8u+0u],
   intermediate_memory[x*8u+4u+0u+y*2u][y*8u+0u],
   intermediate_memory[x*8u+0u+1u+y*2u][y*8u+4u],
   intermediate_memory[x*8u+4u+1u+y*2u][y*8u+4u],
  ));
  mip_5.Store(workgroup_id*2u+int2(x,y), float4(v));
  intermediate_memory[x+y*2u][0u]=v;
 }
}

void downsample_mip_5(uint2 workgroup_id,uint local_invocation_index) {
 if (local_invocation_index<1u) {
  let v=reduce_4(float4(
   intermediate_memory[0u][0u],
   intermediate_memory[1u][0u],
   intermediate_memory[2u][0u],
   intermediate_memory[3u][0u],
  ));
  mip_6.Store(workgroup_id, float4(v));
 }
}

void downsample_mips_6_and_7(uint x,uint y) {
 float4 v = {};
 var tex=uint2(x*4u+0u,y*4u+0u);
 var pix=uint2(x*2u+0u,y*2u+0u);
 v[0]=reduce_load_mip_6(tex);
 mip_7.Store(pix, float4(v[0]));
 tex=uint2(x*4u+2u,y*4u+0u);
 pix=uint2(x*2u+1u,y*2u+0u);
 v[1]=reduce_load_mip_6(tex);
 mip_7.Store(pix, float4(v[1]));
 tex=uint2(x*4u+0u,y*4u+2u);
 pix=uint2(x*2u+0u,y*2u+1u);
 v[2]=reduce_load_mip_6(tex);
 mip_7.Store(pix, float4(v[2]));
 tex=uint2(x*4u+2u,y*4u+2u);
 pix=uint2(x*2u+1u,y*2u+1u);
 v[3]=reduce_load_mip_6(tex);
 mip_7.Store(pix, float4(v[3]));
 if (constants.max_mip_level<=7u) {
  return;
 }
 let vr=reduce_4(v);
 mip_8.Store(int2(x,y), float4(vr));
 intermediate_memory[x][y]=vr;
}

void downsample_mips_8_to_11(uint x,uint y,uint local_invocation_index) {
 if (constants.max_mip_level<=8u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_8(x,y,local_invocation_index);
 if (constants.max_mip_level<=9u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_9(x,y,local_invocation_index);
 if (constants.max_mip_level<=10u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_10(x,y,local_invocation_index);
 if (constants.max_mip_level<=11u) {
  return;
 }
 GroupMemoryBarrierWithGroupSync();
 downsample_mip_11(local_invocation_index);
}

void downsample_mip_8(uint x,uint y,uint local_invocation_index) {
 if (local_invocation_index<64u) {
  let v=reduce_4(float4(
   intermediate_memory[x*2u+0u][y*2u+0u],
   intermediate_memory[x*2u+1u][y*2u+0u],
   intermediate_memory[x*2u+0u][y*2u+1u],
   intermediate_memory[x*2u+1u][y*2u+1u],
  ));
  mip_9.Store(int2(x,y), float4(v));
  intermediate_memory[x*2u+y%2u][y*2u]=v;
 }
}

void downsample_mip_9(uint x,uint y,uint local_invocation_index) {
 if (local_invocation_index<16u) {
  let v=reduce_4(float4(
   intermediate_memory[x*4u+0u+0u][y*4u+0u],
   intermediate_memory[x*4u+2u+0u][y*4u+0u],
   intermediate_memory[x*4u+0u+1u][y*4u+2u],
   intermediate_memory[x*4u+2u+1u][y*4u+2u],
  ));
  mip_10.Store(int2(x,y), float4(v));
  intermediate_memory[x*4u+y][y*4u]=v;
 }
}

void downsample_mip_10(uint x,uint y,uint local_invocation_index) {
 if (local_invocation_index<4u) {
  let v=reduce_4(float4(
   intermediate_memory[x*8u+0u+0u+y*2u][y*8u+0u],
   intermediate_memory[x*8u+4u+0u+y*2u][y*8u+0u],
   intermediate_memory[x*8u+0u+1u+y*2u][y*8u+4u],
   intermediate_memory[x*8u+4u+1u+y*2u][y*8u+4u],
  ));
  mip_11.Store(int2(x,y), float4(v));
  intermediate_memory[x+y*2u][0u]=v;
 }
}

void downsample_mip_11(uint local_invocation_index) {
 if (local_invocation_index<1u) {
  let v=reduce_4(float4(
   intermediate_memory[0u][0u],
   intermediate_memory[1u][0u],
   intermediate_memory[2u][0u],
   intermediate_memory[3u][0u],
  ));
  mip_12.Store(uint2(0u,0u), float4(v));
 }
}

uint2 remap_for_wave_reduction(uint a) {
 return uint2(
  ((a >> 2u) & 6u) | (a & 1u),
  ((a >> 3u) & 4u) | ((a >> 1u) & 3u),
 );
}

float reduce_load_mip_0(uint2 tex) {
 let a=load_mip_0(tex.x,tex.y);
 let b=load_mip_0(tex.x+1u,tex.y);
 let c=load_mip_0(tex.x,tex.y+1u);
 let d=load_mip_0(tex.x+1u,tex.y+1u);
 return reduce_4(float4(a,b,c,d));
}

// The farthest of mip 6's 2x2 texels at tex, each clamped to the level. The
// second pass reduces 64x64 texels of mip 6, more than a level narrower
// than that holds, and a load past it reads zero (the farthest depth) on
// DX12 and robust Vulkan, which every level that reduction reaches would
// take. The clamped texel lies under every texel of the levels below that
// covers the one asked for, so their minimum is the depth's.
float reduce_load_mip_6(uint2 tex) {
 let last=textureDimensions(mip_6_input)-uint2(1u);
 return reduce_4(float4(
  mip_6_input[min(tex+uint2(0u,0u),last)].r,
  mip_6_input[min(tex+uint2(0u,1u),last)].r,
  mip_6_input[min(tex+uint2(1u,0u),last)].r,
  mip_6_input[min(tex+uint2(1u,1u),last)].r,
 ));
}

// The depth at virtual texel (x, y) of the source scaled up to sides of the
// next power of two above its own (doubled where a side is one already),
// as sampling such a scaled depth would give, without building it: the
// minimum of the 2x2 texels of the depth about that point.
float load_mip_0(uint x,uint y) {
 let actual_size=textureDimensions(mip_0).xy;
 let virtual_size=uint2(next_power_of_two(actual_size.x),next_power_of_two(actual_size.y));
 let virtual_uv=(float2(float(x),float(y))+0.5)/float2(virtual_size);
 return reduce_4(mip_0.Gather(depth_sampler,virtual_uv));
}

float reduce_4(float4 v) {
 return min(min(v.x,v.y),min(v.z,v.w));
}

// The next power of two above x, even where x is one.
uint next_power_of_two(uint x) {
 return 1u<<(1u+uint(firstbithigh(x)));
}
