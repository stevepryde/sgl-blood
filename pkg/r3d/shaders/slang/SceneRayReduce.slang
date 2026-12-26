// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// One lane per workgroup of the original dispatch. Low-word atomic
// addition returns the previous value, so exactly one lane carries on wrap.
struct SceneRayTotals {
 Atomic<uint> rays[2];
 Atomic<uint> hardware_queries[2];
 Atomic<uint> rejected_hits[2];
 Atomic<uint> retries[2];
 Atomic<uint> candidates[2];
 Atomic<uint> confirmed[2];
 Atomic<uint> hardware_exhausted[2];
 Atomic<uint> most_hardware_queries;
 Atomic<uint> portable_queries[2];
 Atomic<uint> visits[2];
 Atomic<uint> walk_exhausted[2];
 Atomic<uint> most_visits;
};
[[vk::binding(0, 0)]] Texture2DArray<uint4> group_costs;
[[vk::binding(1, 0)]] RWStructuredBuffer<SceneRayTotals> totals;
void scene_sum_costs(uint index,uint slot) {
 let width=textureDimensions(group_costs).x;
 let pixel=uint2(index%width,index/width);
 let a=group_costs[uint3(pixel,slot*3u+0u)];
 let b=group_costs[uint3(pixel,slot*3u+1u)];
 let c=group_costs[uint3(pixel,slot*3u+2u)];
 if (totals[slot].rays[0].add(a.x)>0xffffffffu-a.x) {
  totals[slot].rays[1].add(1u);
 }
 if (totals[slot].hardware_queries[0].add(a.y)>0xffffffffu-a.y) {
  totals[slot].hardware_queries[1].add(1u);
 }
 if (totals[slot].rejected_hits[0].add(a.z)>0xffffffffu-a.z) {
  totals[slot].rejected_hits[1].add(1u);
 }
 if (totals[slot].retries[0].add(a.w)>0xffffffffu-a.w) {
  totals[slot].retries[1].add(1u);
 }
 if (totals[slot].candidates[0].add(b.x)>0xffffffffu-b.x) {
  totals[slot].candidates[1].add(1u);
 }
 if (totals[slot].confirmed[0].add(b.y)>0xffffffffu-b.y) {
  totals[slot].confirmed[1].add(1u);
 }
 if (totals[slot].hardware_exhausted[0].add(b.z)>0xffffffffu-b.z) {
  totals[slot].hardware_exhausted[1].add(1u);
 }
 totals[slot].most_hardware_queries.max(b.w);
 if (totals[slot].portable_queries[0].add(c.x)>0xffffffffu-c.x) {
  totals[slot].portable_queries[1].add(1u);
 }
 if (totals[slot].visits[0].add(c.y)>0xffffffffu-c.y) {
  totals[slot].visits[1].add(1u);
 }
 if (totals[slot].walk_exhausted[0].add(c.z)>0xffffffffu-c.z) {
  totals[slot].walk_exhausted[1].add(1u);
 }
 totals[slot].most_visits.max(c.w);
}
