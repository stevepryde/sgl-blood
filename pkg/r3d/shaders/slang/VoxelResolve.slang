// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include "RoundEven.slang"
#include "DynamicGi.slang"
#include "VoxelSurface.slang"
#include "VoxelCommon.slang"

// A lane owns a whole cell, including its two packed caster words.
// Empty cells overwrite old contents too, so removals need no inverse.
[[vk::binding(5, 0)]] RWStructuredBuffer<VoxelSurface> surfaces;
[[vk::binding(3, 0)]] RWStructuredBuffer<Atomic<uint>> counts;
[[vk::binding(8, 0)]] RWStructuredBuffer<uint> occupied;
[[vk::binding(9, 0)]] RWStructuredBuffer<VoxelDispatches> dispatches;
float take(uint i) {
 let lo=sums[i].exchange(0u);
 let hi=sums[i+1u].exchange(0u);
 return float(hi)*4294967296.+float(lo);
}
float coverage(float w) {
 return select(w>0., clamp(w/AREA_UNITS,1./255.,1.), 0.);
}
void clear_jobs() {
 jobs[0].store(0u);
 large_jobs[0].store(0u);
 dispatches[0].tri_x=0u;
 dispatches[0].tri_y=0u;
 dispatches[0].tri_z=0u;
 dispatches[0].large_x=0u;
 dispatches[0].large_y=0u;
 dispatches[0].large_z=0u;
}
// Reset job counters between section batches without clearing brick counts.
[shader("compute")]
[numthreads(1,1,1)]
void reset_section_jobs() {
 clear_jobs();
}
// Build the 2D-flattened indirect dispatch for triangle-parallel chunks.
[shader("compute")]
[numthreads(1,1,1)]
void prepare_tri_dispatch() {
 let count=jobs[0].load();
 if (count==0u) {
  dispatches[0].tri_x=0u;
  dispatches[0].tri_y=0u;
  dispatches[0].tri_z=0u;
 }else{
  dispatches[0].tri_x=min(count,VOXEL_ROWS);
  dispatches[0].tri_y=(count+VOXEL_ROWS-1u)/VOXEL_ROWS;
  dispatches[0].tri_z=1u;
 }
}
// Build the 2D-flattened indirect dispatch for large-triangle 8x8 workgroups.
[shader("compute")]
[numthreads(1,1,1)]
void prepare_large_dispatch() {
 let count=min(large_jobs[0].load(),LARGE_JOB_CAPACITY);
 if (count==0u) {
  dispatches[0].large_x=0u;
  dispatches[0].large_y=0u;
  dispatches[0].large_z=0u;
 }else{
  dispatches[0].large_x=min(count,VOXEL_ROWS);
  dispatches[0].large_y=(count+VOXEL_ROWS-1u)/VOXEL_ROWS;
  dispatches[0].large_z=1u;
 }
}
// Reset intersection dispatch before resolve. The low 12 bits count up
// to 512 x 6 faces per brick. The upper bits count occupied cells.
[shader("compute")]
[numthreads(1,1,1)]
void reset_jobs(uint3 id : SV_GroupID) {
 if (id.y==0u) { clear_jobs(); }
 let b=bricks[id.y];
 counts[brick_index(grid,b.cascade,b.base)].store(0u);
}
[shader("compute")]
[numthreads(VOXEL_BRICK,VOXEL_BRICK,1)]
void resolve(uint3 id : SV_GroupID,uint3 lane : SV_GroupThreadID) {
 let brick=bricks[id.y];
 let q=uint3(lane.xy,id.x);
 let base=scratch_base(id.y,q);
 VoxelSurface cell = {};
 var mask=0u;
 for(var f=0u;f<VOXEL_FACES;f++){
  let i=base+f*VOXEL_SUM_WORDS;
  let w=take(i);
  let caster_lo=sums[i+2u].exchange(0u);
  let caster_hi=sums[i+3u].exchange(0u);
  let lit=(caster_hi&0x80000000u)!=0u;
  let caster_sum=float(caster_hi&0x7fffffffu)*4294967296.+float(caster_lo);
  let caster=uint(round_even(coverage(caster_sum)*255.));
  cell.caster[f/4u]|=caster<<((f%4u)*8u);
  if (lit) { cell.caster[1u]|=1u<<(16u+f); }
  if (w==0.) { continue; }
  mask|=1u<<f;
  let a=float3(take(i+4u),take(i+6u),take(i+8u))/(255.*w);
  // A luminous overlay on a dark backing retains its projected area.
  // Average overlapping emitters once their own coverage saturates.
  let emitting=take(i+16u);
  let area=max(min(w,AREA_UNITS),emitting);
  let e=float3(take(i+10u),take(i+12u),take(i+14u))/(256.*area);
  cell.albedo_opacity[f]=pack4x8unorm(float4(a,coverage(w)));
  // Keep depth order when a coarser grid merges a whole intervening
  // sheet with a light. Coincident or overlapping layers still share area.
  let source=asfloat(sums[i+18u].exchange(0u));
  let occluder=1.-asfloat(sums[i+19u].exchange(0u));
  let blocked=select(source+VOXEL_EPS<occluder, saturate((w-emitting)/AREA_UNITS), 0.);
  cell.emission[f]=voxel_pack_hdr(e*(1.-blocked));
 }
 let index=voxel_index(grid,brick.cascade,brick.base+q);
 surfaces[index]=cell;
 if (mask!=0u) {
  let key=brick_index(grid,brick.cascade,brick.base);
  let offset=counts[key].add(4096u+countbits(mask))&4095u;
  let start=2u+face_start(grid,key)+offset;
  for(var i=0u;i<VOXEL_FACES;i++){
   if (mask==0u) {break;}
   let f=firstbitlow(mask);
   occupied[start+i]=pack_face(q+uint3(f*asuint(grid.eye_n.w),0u,0u));
   mask&=mask-1u;
  }
 }
}
