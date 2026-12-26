// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The candidate query for a TLAS with masked geometry on a device
// that runs a candidate loop (`shading::scene_rays::METAL_FORM`: Metal, validated
// and measured on an Apple M5, #211). naga 30's MSL writer lowers it
// through Metal's `intersection_query` (`back/msl/ray.rs`: `reset`
// 363–368, each proceed one `next()` 386–417, a confirmation
// `commit_triangle_intersection()` 472–495, guarded by its ray-query
// initialisation tracking); its SPIR-V writer (Vulkan;
// `back/spv/ray/query.rs`, proceed 637–781, confirm 1081–1211, candidate
// and committed reads 15–500) and HLSL writer (DX12; `back/hlsl/ray.rs`,
// `Proceed` 424, `CommitNonOpaqueTriangleHit` 529, candidate reads
// 143–222) lower it too, where it is not yet the default
// (`LOWERED_FORM`). Every BLAS
// geometry is opaque but a masked mesh's, so the hardware reports each
// triangle of a masked mesh a query crosses as a candidate, and the loop
// runs the whole shared predicate on it, the cut-out test included,
// confirming an accepted one, as Wicked Engine 4323a33c confirms its
// alpha-tested candidates (`rtreflectionCS.hlsl` 82–109;
// `screenspaceshadowCS.hlsl` 232–256). Opaque geometry never yields a
// candidate: its committed hit goes to the shared predicate and the
// re-trace as the baseline's does (scene_hardware_trace), with the side
// rules, since the per-instance cull exemptions Wicked gives mirrored
// instances and double-sided materials are not available.
// The committed hit of one query of `ray` from `t_min` over kinds `mask`
// (SCENE_KIND_*, their instance masks), the nearest or, with `first_hit`,
// the first committed, each candidate on the way judged by the shared
// predicate (with `receiver`, `sides` and `open_end`) and confirmed where
// it accepts it. Each candidate is a step of `steps` (AR-12): at the cap
// the query stops by returning and the ray reports a miss, so its
// proceeds (on Metal, `next()` calls) pass the ray's remaining steps by
// one at most. A triangle reported twice is judged the same twice.
// Under the candidate form every masked mesh's BLAS geometry is non-opaque,
// so committed hits that did not come from the candidate loop are opaque and
// need no alpha-mask texel test.
// Slang does not expose WebGPU's wgpu_ray_query extension. Keep the
// query local to this invocation on both targets. The WGSL intrinsics
// below name the same local query and leave the acceptance logic shared.
#ifdef BASELINE
static const bool SCENE_HARDWARE_COMMITTED_MASKED=true;
#else
static const bool SCENE_HARDWARE_COMMITTED_MASKED=false;
#endif
#ifdef SGL_WGSL
void begin_query(uint flags,uint mask,float lo,float hi,float3 origin,float3 direction) {
 __intrinsic_asm "var query: ray_query; rayQueryInitialize(&query,scene_tlas,RayDesc($0,$1,$2,$3,$4,$5))";
}
bool advance_query() { __intrinsic_asm "rayQueryProceed(&query)"; }
void confirm_query() { __intrinsic_asm "rayQueryConfirmIntersection(&query)"; }
bool CandidateTriangle() { __intrinsic_asm "rayQueryGetCandidateIntersection(&query).kind == RAY_QUERY_INTERSECTION_TRIANGLE"; }
uint CandidateInstanceID() { __intrinsic_asm "rayQueryGetCandidateIntersection(&query).instance_custom_data"; }
uint CandidateGeometryIndex() { __intrinsic_asm "rayQueryGetCandidateIntersection(&query).geometry_index"; }
uint CandidatePrimitiveIndex() { __intrinsic_asm "rayQueryGetCandidateIntersection(&query).primitive_index"; }
float2 CandidateTriangleBarycentrics() { __intrinsic_asm "rayQueryGetCandidateIntersection(&query).barycentrics"; }
float CandidateTriangleRayT() { __intrinsic_asm "rayQueryGetCandidateIntersection(&query).t"; }
bool CommittedTriangle() { __intrinsic_asm "rayQueryGetCommittedIntersection(&query).kind == RAY_QUERY_INTERSECTION_TRIANGLE"; }
uint CommittedInstanceID() { __intrinsic_asm "rayQueryGetCommittedIntersection(&query).instance_custom_data"; }
uint CommittedGeometryIndex() { __intrinsic_asm "rayQueryGetCommittedIntersection(&query).geometry_index"; }
uint CommittedPrimitiveIndex() { __intrinsic_asm "rayQueryGetCommittedIntersection(&query).primitive_index"; }
float2 CommittedTriangleBarycentrics() { __intrinsic_asm "rayQueryGetCommittedIntersection(&query).barycentrics"; }
float CommittedRayT() { __intrinsic_asm "rayQueryGetCommittedIntersection(&query).t"; }
#endif

RawSceneHit scene_hardware_query(SceneRay ray,float t_min,uint mask,bool first_hit,uint2 receiver,uint sides,bool open_end,inout uint steps) {
 let miss=RawSceneHit(uint4(0u),float4(0.));
 let flags=(first_hit ? RAY_FLAG_ACCEPT_FIRST_HIT_AND_END_SEARCH : RAY_FLAG_NONE)
          | (SCENE_HARDWARE_COMMITTED_MASKED ? RAY_FLAG_FORCE_OPAQUE : RAY_FLAG_NONE);
#ifdef SGL_WGSL
 begin_query(flags,mask,t_min,ray.direction.w,ray.origin.xyz,ray.direction.xyz);
#else
 RayQuery<RAY_FLAG_NONE> query;
 query.TraceRayInline(scene_tlas,flags,mask,RayDesc(ray.origin.xyz,t_min,ray.direction.xyz,ray.direction.w));
#endif
#ifdef BASELINE
 // Forced opacity over triangles completes in a single step. An
 // unfinished traversal has no committed result we can consume.
#ifdef SGL_WGSL
 if (advance_query()) { return miss; }
#else
 if (query.Proceed()) { return miss; }
#endif
#else
 var confirmed=uint3(0xffffffffu);
#ifdef SGL_WGSL
 while (advance_query()) {
#else
 while (query.Proceed()) {
#endif
  if (!scene_hardware_step(steps)) { return miss; }
#ifdef SGL_WGSL
  if (!CandidateTriangle()) { continue; }
  let triangle=scene_hardware_triangle(CandidateInstanceID(),CandidateGeometryIndex(),CandidatePrimitiveIndex());
  let coords=float4(CandidateTriangleRayT(),CandidateTriangleBarycentrics(),0.);
#else
  if (query.CandidateType()!=CANDIDATE_NON_OPAQUE_TRIANGLE) { continue; }
  let triangle=scene_hardware_triangle(query.CandidateInstanceID(),query.CandidateGeometryIndex(),query.CandidatePrimitiveIndex());
  let coords=float4(query.CandidateTriangleRayT(),query.CandidateTriangleBarycentrics(),0.);
#endif
  if (ray_observation_enabled) { scene_ray_work.candidates+=1u; }
  let hit=RawSceneHit(uint4(SCENE_HARDWARE_COMMITTED,triangle),coords);
  if (scene_hardware_accepts(ray,hit,receiver,sides,open_end,true)) {
#ifdef SGL_WGSL
   confirm_query();
#else
   query.CommitNonOpaqueTriangleHit();
#endif
   if (ray_observation_enabled) { scene_ray_work.confirmed+=1u; }
   confirmed=triangle;
  }
 }
#endif
#ifdef SGL_WGSL
 if (!CommittedTriangle()) { return miss; }
 let triangle=scene_hardware_triangle(CommittedInstanceID(),CommittedGeometryIndex(),CommittedPrimitiveIndex());
 let coords=float4(CommittedRayT(),CommittedTriangleBarycentrics(),0.);
#else
 if (query.CommittedStatus()!=COMMITTED_TRIANGLE_HIT) { return miss; }
 let triangle=scene_hardware_triangle(query.CommittedInstanceID(),query.CommittedGeometryIndex(),query.CommittedPrimitiveIndex());
 let coords=float4(query.CommittedRayT(),query.CommittedTriangleBarycentrics(),0.);
#endif
#ifdef BASELINE
 let judged=SCENE_HARDWARE_COMMITTED;
#else
 let judged=select(all(triangle==confirmed), SCENE_HARDWARE_ACCEPTED, SCENE_HARDWARE_COMMITTED);
#endif
 return RawSceneHit(uint4(judged,triangle),coords);
}
