// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The trace already uses all eight Basic storage buffers. Reduce locally
// into one array texture, three RGBA layers per record. Workgroup totals
// fit u32: even 32 shadow lanes each tracing 32 lights at the 65536-node
// cap visit only 2^26 nodes. No regular entry point uses these resources.
// Use a non-atomic workgroup array rather than threadgroup atomics: Apple M5
// Metal drops occasional threadgroup atomicAdd updates on the first counter
// word after hardware ray-query passes.
[[vk::binding(17, 3)]] [format("rgba32ui")] WTexture2DArray<uint4> scene_costs;
// Maximum workgroup size across all observed ray passes (traced
// shadows 32, world reflections 64; AR-12).
#ifdef SHADOW_COSTS
static const uint SCENE_COST_LANES=32u;
#else
static const uint SCENE_COST_LANES=64u;
#endif
groupshared SceneRayWork scene_lane_costs[SCENE_COST_LANES];
#ifdef CUSTOM_COSTS
// Native threadgroup memory is uninitialized. Custom entries supply
// the number of lanes in their workgroup so we read only written records.
void scene_store_costs(uint index,uint lane,uint slot,SceneRayWork work,uint lanes) {
 let count=min(lanes,SCENE_COST_LANES);
#else
void scene_store_costs(uint index,uint lane,uint slot,SceneRayWork work) {
 let count=SCENE_COST_LANES;
#endif
 if (lane<SCENE_COST_LANES) {
  scene_lane_costs[lane]=work;
 }
 GroupMemoryBarrierWithGroupSync();
 if (lane==0u) {
  var total=SceneRayWork();
  for (var i=0u;i<count;i++) {
   let w=scene_lane_costs[i];
   total.rays+=w.rays;
   total.hardware_queries+=w.hardware_queries;
   total.rejected_hits+=w.rejected_hits;
   total.retries+=w.retries;
   total.candidates+=w.candidates;
   total.confirmed+=w.confirmed;
   total.hardware_exhausted+=w.hardware_exhausted;
   total.most_hardware_queries=max(total.most_hardware_queries,w.most_hardware_queries);
   total.portable_queries+=w.portable_queries;
   total.visits+=w.visits;
   total.walk_exhausted+=w.walk_exhausted;
   total.most_visits=max(total.most_visits,w.most_visits);
  }
  let width=textureDimensions(scene_costs).x;
  let pixel=uint2(index%width,index/width);
  scene_costs.Store(uint3(pixel,slot*3u+0u), uint4(
   total.rays,
   total.hardware_queries,
   total.rejected_hits,
   total.retries,
  ));
  scene_costs.Store(uint3(pixel,slot*3u+1u), uint4(
   total.candidates,
   total.confirmed,
   total.hardware_exhausted,
   total.most_hardware_queries,
  ));
  scene_costs.Store(uint3(pixel,slot*3u+2u), uint4(
   total.portable_queries,
   total.visits,
   total.walk_exhausted,
   total.most_visits,
  ));
 }
 GroupMemoryBarrierWithGroupSync();
}
