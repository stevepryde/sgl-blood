// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A ray's kinds of instance, as bits: the instance BVHs the walk takes
// and the mobility bits of a TLAS mask (`scene::rays::acceleration`,
// `MASK_STATIC` and `MASK_MOVING`). Only scene_hardware_trace maps them
// to the directional caster bits.
static const uint SCENE_KIND_STATIC=1u;
static const uint SCENE_KIND_MOVING=2u;
static const uint SCENE_KINDS_ALL=SCENE_KIND_STATIC|SCENE_KIND_MOVING;

// Only observed entry points consume this invocation's counters. The
// ordinary pipelines specialise away every update.
[[vk::constant_id(205)]] const bool ray_observation_enabled = false;
struct SceneRayWork {
 uint rays;
 uint hardware_queries;
 uint rejected_hits;
 uint retries;
 uint candidates;
 uint confirmed;
 uint hardware_exhausted;
 uint most_hardware_queries;
 uint portable_queries;
 uint visits;
 uint walk_exhausted;
 uint most_visits;
};
static SceneRayWork scene_ray_work = {};

// All paths reject invalid rays before touching a structure. Each root
// supplies scene_trace_valid for the coverage of this frame.
RawSceneHit scene_trace(SceneRay ray,uint kinds,bool any_hit,uint2 receiver,uint sides,bool open_end) {
 if (!scene_ray_valid(ray)) {
  return RawSceneHit(uint4(0u),float4(0.));
 }
 if (ray_observation_enabled) {
  scene_ray_work.rays+=1u;
 }
 return scene_trace_valid(ray,kinds,any_hit,receiver,sides,open_end);
}

// The nearest hit accepting `sides` (SCENE_SIDES_*).
RawSceneHit scene_trace_nearest(SceneRay ray,uint sides) {
 return scene_trace(ray,SCENE_KINDS_ALL,false,uint2(0u),sides,false);
}

// Closed [t_min,t_max] visibility interval, blocked by the triangles whose
// `sides` (SCENE_SIDES_*) it accepts. Direction may be non-unit. Callers
// choose geometric ray-origin offsets and emitter endpoints; this adds no bias.
bool scene_segment_visible(float3 origin,float3 direction,float t_min,float t_max,uint sides) {
 let ray=SceneRay(float4(origin,t_min),float4(direction,t_max));
 return scene_trace(ray,SCENE_KINDS_ALL,true,uint2(0u),sides,false).intersection.x==0u;
}

// The nearest hit of either kind, leaving `receiver`, as raster sides it.
RawSceneHit scene_trace_nearest_except_receiver(SceneRay ray,uint2 receiver) {
 return scene_trace(ray,SCENE_KINDS_ALL,false,receiver,SCENE_SIDES_AS_RASTER,false);
}

// The nearest moving hit, leaving `receiver`, as raster sides it.
RawSceneHit scene_trace_moving_except_receiver(SceneRay ray,uint2 receiver) {
 return scene_trace(ray,SCENE_KIND_MOVING,false,receiver,SCENE_SIDES_AS_RASTER,false);
}

// Visibility to a moving hit needs only a static any-hit in [t_min,t_hit).
// Like Wicked's TraceRay_Any (raytracingHF.hlsli, revision
// 2ff1d9e7b36091d6edf9f823af77e6bc9af20e3b, MIT), stop on the first blocker.
bool scene_static_segment_visible_except_receiver(SceneRay ray,uint2 receiver) {
 return scene_trace(ray,SCENE_KIND_STATIC,true,receiver,SCENE_SIDES_AS_RASTER,true).intersection.x==0u;
}
