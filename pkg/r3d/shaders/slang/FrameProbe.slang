// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "FrameProbeStats.slang"
#include <sgl/color_space.slang>
#include <sgl/dimensions.slang>
// Diagnostic only: classify raw IEEE values, never modify the rendered image.
// RGB has three channels; every classification and save visits each once (AR-12).
static const uint FRAME_PROBE_CHANNELS=3u;
[[vk::binding(0, 0)]] Texture2D<float4> current;
[[vk::binding(1, 0)]] Texture2D<float4> source;
struct Params {
 uint stage;
 uint compare_source;
 uint2 pad;
};
[[vk::binding(3, 0)]] ConstantBuffer<Params> params;
void save(uint base,uint2 p,uint3 v,uint3 s) {
 stats[base].store(p.x);
 stats[base+1u].store(p.y);
 for(var i=0u;i<FRAME_PROBE_CHANNELS;i++) {
  stats[base+2u+i].store(v[i]);
  stats[base+5u+i].store(s[i]);
 }
}
[shader("compute")]
[numthreads(8,8,1)]
void main(uint3 id : SV_DispatchThreadID) {
 if (any(id.xy>=textureDimensions(current))) {
  return;
 }
 let current_rgb=current[int2(id.xy)].rgb;
 let source_rgb=source[int2(id.xy)].rgb;
 let v=asuint(current_rgb);
 let s=asuint(source_rgb);
 let v_finite=all_finite(float4(current_rgb,0.));
 let base=params.stage*32u;
 stats[base+31u].store(1u);
 let zero=all((v&uint3(0x7fffffffu))==uint3(0u));
 if (zero) {
  stats[base].add(1u);
 }
 if (!v_finite) {
  if (stats[base+1u].add(1u)==0u) {
   save(base+8u,id.xy,v,s);
  }
 }
 if (v_finite && any(((v&uint3(0x80000000u))!=uint3(0u)) & ((v&uint3(0x7fffffffu))!=uint3(0u)))) {
  stats[base+2u].add(1u);
 }
 if (any((v&uint3(0x7fffffffu))>uint3(0x7f800000u))) {
  stats[base+5u].add(1u);
 }
 if (any(v==uint3(0x7f800000u))) {
  stats[base+6u].add(1u);
 }
 if (any(v==uint3(0xff800000u))) {
  stats[base+7u].add(1u);
 }
 let source_positive=all_finite(float4(source_rgb,0.)) && any((s>uint3(0u)) & (s<uint3(0x7f800000u)));
 if (params.compare_source!=0u && zero && source_positive) {
  if (stats[base+3u].add(1u)==0u) {
   save(base+16u,id.xy,v,s);
  }
 }
 for(var i=0u;i<FRAME_PROBE_CHANNELS;i++) {
  if (v[i]<0x7f800000u) {
   stats[base+4u].max(v[i]);
  }
 }
}
