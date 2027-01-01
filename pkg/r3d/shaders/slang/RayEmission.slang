// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>
#include <sgl/dimensions.slang>
#include "MipFootprint.slang"

// Same linear footprint as mip_chains.wgsl. Each dispatch reads only the
// preceding level. Source and destination words are absolute, zero source
// selects the game texture. The fourth half is unused.
[[vk::binding(0, 0)]] Texture2D<float4> source;
[[vk::binding(1, 0)]] RWStructuredBuffer<uint> words;
struct Level {
 uint src;
 uint dst;
 uint2 size;
};
[[vk::binding(2, 0)]] ConstantBuffer<Level> level;

float3 read_hdr(uint x,uint y) {
 let at=level.src+2u*(x+y*level.size.x);
 return float3(unpackHalf2(words[at]),unpackHalf2(words[at+1u]).x);
}
float3 hdr_row(MipFootprint columns,uint y) {
 let x=columns.first;
 var sum=columns.shares.x*read_hdr(x,y);
 if (columns.shares.y>0.) { sum+=columns.shares.y*read_hdr(x+1u,y); }
 if (columns.shares.z>0.) { sum+=columns.shares.z*read_hdr(x+2u,y); }
 return sum;
}

[shader("compute")]
[numthreads(8,8,1)]
void refresh(uint3 id : SV_DispatchThreadID) {
 let size=select(level.src==0u, level.size, max(level.size/2u,uint2(1u)));
 if (any(id.xy>=size)) { return; }
 float3 rgb = {};
 if (level.src==0u) {
  rgb=source[id.xy].rgb;
 } else {
  let columns=mip_footprint(id.x,level.size.x);
  let rows=mip_footprint(id.y,level.size.y);
  rgb=rows.shares.x*hdr_row(columns,rows.first);
  if (rows.shares.y>0.) { rgb+=rows.shares.y*hdr_row(columns,rows.first+1u); }
  if (rows.shares.z>0.) { rgb+=rows.shares.z*hdr_row(columns,rows.first+2u); }
 }
 let at=level.dst+2u*(id.x+size.x*id.y);
 let bounded=clamp(rgb,float3(0.),float3(65504.));
 words[at]=packHalf2(bounded.xy);
 words[at+1u]=packHalf2(float2(bounded.z,1.));
}
