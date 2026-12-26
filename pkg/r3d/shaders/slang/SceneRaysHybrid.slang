// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The nearer of `ray`'s hit in the TLAS and the portable walk's over the
// instance BVHs of the same kinds (`kinds`), which on a hardware-traced
// frame bound the capture-visible instances the TLAS does not hold: under
// the baseline form those whose model has a masked mesh (predicate
// instances), and under either those whose model's BLAS is pending or
// that the device's limits left out. A visibility ray is
// occluded by either. The walk keeps its own visit budget beside the
// hardware's steps; either exhausted, the ray reports a miss.
RawSceneHit scene_trace_valid(SceneRay ray,uint kinds,bool any_hit,uint2 receiver,uint sides,bool open_end) {
 var steps=0u;
 let hit=scene_hardware_trace(ray,kinds,any_hit,receiver,sides,open_end,steps);
 if (scene_hardware_exhausted(steps)) {
  return RawSceneHit(uint4(0u),float4(0.));
 }
 if (any_hit && hit.intersection.x!=0u) {
  return hit;
 }
 return scene_walk(ray,kinds,any_hit,receiver,sides,open_end,hit);
}
