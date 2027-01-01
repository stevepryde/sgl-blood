// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
[[vk::binding(0, 7)]] StructuredBuffer<uint> sgl_sizes;
#include "Particles.slang"

// Wicked Engine 4323a33, WickedEngine/wiEmittedParticle.cpp (MIT,
// LICENSE-wicked.txt). Emit then indirectly simulate into a dense next
// list. Appending a whole record keeps the committed list immutable.

[[vk::binding(0, 0)]] ConstantBuffer<ParticleParams> params;
[[vk::binding(1, 0)]] StructuredBuffer<uint4> live;
[[vk::binding(2, 0)]] RWStructuredBuffer<Atomic<uint>> output_particles;
[[vk::binding(3, 0)]] RWStructuredBuffer<Atomic<uint>> groups;
[[vk::binding(4, 0)]] StructuredBuffer<Burst> bursts;
[[vk::binding(5, 0)]] Texture3D<float4> flow;
[[vk::constant_id(0)]] const uint PARTICLE_LANES = 64u;
[[vk::constant_id(1)]] const bool extended_appearance = false;

float3 advection(float3 p) {
 let size=textureDimensions(flow);
 let cell=min(uint3(p/params.extent*float3(size)),size-1u);
 return flow[cell].xyz;
}

void advance(Particle p,float3 wind) {
 let t=params.dt;
 let age=p.age+t;
 if (age>=params.lifetime) { return; }
 // Exact ballistic drift, followed by exponential damping of momentum.
 let position=p.position+(p.velocity+wind+0.5*t*params.gravity)*t;
 if (!all(position>=float3(0.)) || !all(position<=params.extent)) { return; }
 let velocity=(p.velocity+t*params.gravity)*exp(-params.drag*t);
 // Emission admits at most capacity - live[0].x. Every old or
 // admitted particle appends at most once, so both arrays always fit.
 let slot=output_particles[0].add(1u);
 uint base = 4u + 12u*slot;
 uint4 a = asuint(float4(position, age)), b = asuint(float4(velocity, p.size_factor));
 uint4 c = uint4(asuint(p.position.x), asuint(p.position.y), asuint(p.position.z), p.appearance);
 for (uint i=0; i<4; ++i) {
  output_particles[base+i].store(a[i]);
  output_particles[base+i+4].store(b[i]);
  output_particles[base+i+8].store(c[i]);
 }
 if (slot%PARTICLE_LANES==0u) {
  groups[0].add(1u);
 }
}

// Binary search halves a u32 range each iteration. Real dispatch and
// buffer limits are smaller. Drop a birth if the range fails to converge.
static const uint BURST_SEARCH_STEPS = 32u;
uint burst_index(uint index) {
 var lo=0u;
 var hi=params.burst_count;
 for(var step=0u;step<BURST_SEARCH_STEPS;step++){
  if (lo>=hi) {break;}
  let mid=lo+(hi-lo)/2u;
  if (index<bursts[mid].end) {
   hi=mid;
  } else {
   lo=mid+1u;
  }
 }
 return select(lo==hi, lo, params.burst_count);
}

Particle birth(uint index,Burst b) {
 let birth_word=params.seed+index;
 let word=particle_words(birth_word);
 let noise=float3(variation(word),variation(word+1u),variation(word+2u));
 let scale=1.+variation(word+3u)*params.size_jitter;
 var appearance=birth_word;
 if (!extended_appearance) {
  appearance=asuint(particle_brightness(birth_word,params.brightness_jitter));
 }
 return Particle(b.position,0.,b.velocity+noise*b.spread,scale,b.position,appearance);
}

[shader("compute")]
[numthreads(64,1,1)]
void emit(uint3 id : SV_DispatchThreadID) {
 if (id.x<min(params.count,liveCount()-live[0].x)) {
  let i=burst_index(id.x);
  if (i<params.burst_count) {advance(birth(id.x,bursts[i]),float3(0.));}
 }
}
[shader("compute")]
[numthreads(64,1,1)]
void simulate(uint3 id : SV_DispatchThreadID) {
 if (id.x<live[0].x) {
  advance(readParticle(id.x),float3(0.));
 }
}
[shader("compute")]
[numthreads(64,1,1)]
void emit_field(uint3 id : SV_DispatchThreadID) {
 if (id.x<min(params.count,liveCount()-live[0].x)) {
  let i=burst_index(id.x);
  if (i<params.burst_count) {
   let b=bursts[i];
   advance(birth(id.x,b),advection(b.position));
  }
 }
}
[shader("compute")]
[numthreads(64,1,1)]
void simulate_field(uint3 id : SV_DispatchThreadID) {
 if (id.x<live[0].x) {
  let p=readParticle(id.x);
  advance(p,advection(p.position));
 }
}

uint liveCount() {
 __target_switch {
  case metal: return sgl_sizes[0] > 16u ? (sgl_sizes[0] - 16u) / 48u : 0u;
  default:
   uint count, stride;
   live.GetDimensions(count, stride);
   return count > 1u ? (count - 1u) / 3u : 0u;
 }
}
