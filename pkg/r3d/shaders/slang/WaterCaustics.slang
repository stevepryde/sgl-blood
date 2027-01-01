// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "WaterParams.slang"
#include "Pbr.slang"
#include <sgl/color_space.slang>

// Photon scattering, Ray Tracing Gems II ch. 30 §30.3 (technique only).
// Scatter to horizontal slices in basin space instead of tracing scene
// hits. Every ray spends at most its share, even at a many-to-one fold.
[[vk::binding(0, 0)]] ConstantBuffer<WaterProjection> pool;
[[vk::binding(1, 0)]] RWStructuredBuffer<Atomic<uint>> flux;
[[vk::binding(2, 0)]] [format("rgba16f")] WTexture3D<float4> focused;
[[vk::binding(3, 0)]] StructuredBuffer<float4> cells;
[[vk::binding(4, 0)]] Texture2D<float4> authored;

// Seven is the largest whole projected-area ratio safe at High.
// A ray contributes to any bin at most once, with transmission and
// overlap <= 1: 192² * 4 * 7 * 4096 = 4,227,858,432 < 2^32.
static const float MAX_FLUX=7.;
static const float QUANTA=4096.;
uint bin(uint3 cell) {
 return ((cell.z*pool.side+cell.y)*pool.side+cell.x)*3u;
}
void deposit(int2 cell,uint layer,float3 energy) {
 if (any(cell<int2(0)) || any(cell>=int2(int(pool.side)))) {
  return;
 }
 let i=bin(uint3(uint2(cell),layer));
 let e=uint3(round(energy*QUANTA));
 flux[i].add(e.x);
 flux[i+1u].add(e.y);
 flux[i+2u].add(e.z);
}
float3 clean(float4 v) {
 if (!all_finite(float4(v.xyz,0.))) {
  return float3(0.);
 }
 // Even a vertical cliff and a malformed height must project finitely.
 return clamp(v.xyz,float3(-1e6),float3(1e6));
}
void project(uint3 id,float2 p,float3 a,float3 b,float3 c,float3 d) {
 let t=frac(p);
 let wave=lerp(lerp(a,b,t.x),lerp(c,d,t.x),t.y);
 let depth=lerp(pool.depths.x,pool.depths.y,float(id.z)/float(pool.layers-1u));
 let height=depth+wave.x;
 if (pool.ior==1.) {
  // Straight light, no focusing or surface reflection. Approximate the
  // absorbing column by the local height along the incident direction.
  deposit(int2(id.xy/2u),id.z,volumeAttenuation(clamp(height/max(pool.toward.y,1e-30),0.,1e8),pool.absorption));
  return;
 }
 let normal=normalize(float3(wave.y,1.,wave.z));
 let cosine=dot(normal,pool.toward);
 let ray=refract(-pool.toward,normal,transmission_eta(pool.ior));
 if (cosine<=0. || ray.y>=-1e-5 || height<=0.) {
  return;
 }
 let distance=height/(-ray.y);
 let start=(float2(id.xy)+0.5)*0.5;
 let hit=start+ray.xz*(distance/pool.extent*float(pool.side))-0.5;
 // Each ray covers a translated half-texel square. Its overlap with
 // the next texel starts 1/4 cell before the dividing line and ends
 // 1/4 cell past it. Clip deposits, never snap the centre to a wall.
 if (any(hit<float2(-0.75)) || any(hit>=float2(float(pool.side)-0.25))) {
  return;
 }
 let base=int2(floor(hit));
 let w=clamp(2.*frac(hit)-0.5,float2(0.),float2(1.));
 // Divide projected area by the horizontal cell's projected area.
 let incident=min(cosine/max(normal.y*pool.toward.y,1e-30),MAX_FLUX);
 let thru=1.-pbr_fresnel_schlick(cosine,float3(pool.f0),1.).x;
 // Clamp the path before multiplying by an opaque-channel coefficient.
 let energy=incident*thru*volumeAttenuation(min(distance,1e8),pool.absorption);
 deposit(base,id.z,energy*(1.-w.x)*(1.-w.y));
 deposit(base+int2(1,0),id.z,energy*w.x*(1.-w.y));
 deposit(base+int2(0,1),id.z,energy*(1.-w.x)*w.y);
 deposit(base+int2(1),id.z,energy*w.x*w.y);
}
float2 position(uint3 id) {
 let uv=(float2(id.xy)+0.5)/(2.*float(pool.side));
 return clamp(uv*float2(pool.size)-0.5,float2(0.),float2(pool.size-1u));
}
float3 cell(uint2 p) {
 return clean(cells[p.y*pool.size.x+p.x]);
}
float3 texel(uint2 p) {
 return clean(authored[p]);
}
[shader("compute")]
[numthreads(8,8,1)]
void simulate(uint3 id : SV_DispatchThreadID) {
 let p=position(id);
 let lo=uint2(p);
 let hi=min(lo+1u,pool.size-1u);
 project(id,p,cell(lo),cell(uint2(hi.x,lo.y)),cell(uint2(lo.x,hi.y)),cell(hi));
}
[shader("compute")]
[numthreads(8,8,1)]
void authored_field(uint3 id : SV_DispatchThreadID) {
 let p=position(id);
 let lo=uint2(p);
 let hi=min(lo+1u,pool.size-1u);
 project(id,p,texel(lo),texel(uint2(hi.x,lo.y)),texel(uint2(lo.x,hi.y)),texel(hi));
}
[shader("compute")]
[numthreads(8,8,1)]
void resolve(uint3 id : SV_DispatchThreadID) {
 let i=bin(id);
 let rgb=float3(uint3(flux[i].load(),flux[i+1u].load(),flux[i+2u].load()))/(4.*QUANTA);
 // Unit slope through 4x, asymptote at 8x. Preserve chromaticity.
 let peak=max(rgb.r,max(rgb.g,rgb.b));
 let extra=max(peak-4.,0.);
 let scale=(4.+4.*extra/(4.+extra))/max(4.,peak);
 focused.Store(id, float4(rgb*scale,1.));
}
