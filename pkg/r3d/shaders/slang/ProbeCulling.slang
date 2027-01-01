// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "ProbeSampling.slang"

// Tiled culling of the baked specular probe collection: the probe portion of
// Wicked Engine's lightCullingCS.hlsl (MIT, Turanszki Janos, commit 4323a33)
// with its ADVANCED 2.5D depth mask (Harada et al., "Forward+", SIGGRAPH
// 2012), which Wicked enables by default. Each tile of BLOCKSIZE by BLOCKSIZE
// pixels (Wicked's TILED_CULLING_BLOCKSIZE) records the probes whose influence
// can reach its pixels as PROBE_BUCKETS 32-probe buckets (Wicked's
// SHADER_ENTITY_TILE_BUCKET_COUNT).
// Divergences: WebGPU guarantees no wave intrinsics, so each thread performs
// Wicked's per-wave atomics; SGL's infinite reversed-Z far plane puts sky depth
// (0) at infinity, so sky pixels, which take no probes, stay out of the depth
// bounds, and a tile of sky alone takes none; the tile's frustum planes, box
// and depth bounds are built once a workgroup, by its first thread, into
// workgroup memory, where Wicked's every thread builds them; a pixel's view
// depth is the inverse projection's z and w rows at its device depth
// (CullingCamera::depth), where Wicked's multiplies the whole matrix.
struct CullingCamera {
 // World to Wicked's left-handed view space (x right, y up, z forward), back,
 // and clip to that view space.
 float4x4 view;
 float4x4 inverse_view;
 float4x4 inverse_projection;
 // x: the near clip plane's view depth; y: 1 where the frame's device
 // depths are not this projection's (an oblique clip).
 float4 z_near;
 // A device depth d's view depth is (x d + y) / (z d + w): screen_to_view's
 // z over w at the screen's corner, which no projection's x or y moves.
 float4 depth;
};
[[vk::binding(0, 0)]] DepthTexture2D depth;
[[vk::binding(1, 0)]] ConstantBuffer<CullingCamera> camera;
[[vk::binding(2, 0)]] StructuredBuffer<ProbeCollection> collection;
[[vk::binding(3, 0)]] RWStructuredBuffer<uint> tiles;
static const uint BLOCKSIZE=PROBE_TILE_SIZE;
static const uint THREADSIZE=8u;
static const uint GRANULARITY=4u;
static const uint BUCKETS=PROBE_BUCKETS;
// The eight corners of a box or bounded frustum, visited exactly once (AR-12).
static const uint PROBE_CULLING_CORNERS=8u;
static const float FLT_EPSILON=1.192092896e-07;
groupshared Atomic<uint> min_depth;
groupshared Atomic<uint> max_depth;
groupshared Atomic<uint> depth_mask;
groupshared Atomic<uint> tile[BUCKETS];
// The tile's left, right, top and bottom planes (normal, distance), its
// world-space box (centre, extent) and its view-space depth bounds (x near,
// y far), which the first thread builds.
groupshared float4 tile_planes[4];
groupshared float3 tile_box[2];
groupshared float2 tile_depths;

uint construct_entity_mask(float depth_range_min,float depth_range_recip,float center_z,float radius) {
 let f_min=center_z-radius;
 let f_max=center_z+radius;
 let start=uint(clamp(floor((f_min-depth_range_min)*depth_range_recip),0.,31.));
 let end=uint(clamp(floor((f_max-depth_range_min)*depth_range_recip),0.,31.));
 var mask=0xffffffffu;
 mask>>=31u-(end-start);
 mask<<=start;
 return mask;
}
struct Plane {
 float3 n;
 float d;
};
Plane compute_plane(float3 p0,float3 p1,float3 p2) {
 let v0=p1-p0;
 let v2=p2-p0;
 let n=normalize(cross(v0,v2));
 return Plane(n,dot(n,p0));
}
float3 screen_to_view(float4 screen,float2 dim_rcp) {
 let tex=screen.xy*dim_rcp;
 let clip=float4(float2(tex.x,1.-tex.y)*2.-1.,screen.z,screen.w);
 let view=mul(clip,camera.inverse_projection);
 return view.xyz/view.w;
}
// The view depth of device depth `d` (CullingCamera::depth).
float view_depth(float d) {
 return (camera.depth.x*d+camera.depth.y)/(camera.depth.z*d+camera.depth.w);
}
bool sphere_inside_plane(float3 center,float radius,Plane plane) {
 return dot(plane.n,center)-plane.d < -radius;
}
bool sphere_inside_frustum(float3 center,float radius,Plane planes[4],float z_near,float z_far) {
 var result=!(center.z+radius<z_near || center.z-radius>z_far);
 result=result && !sphere_inside_plane(center,radius,planes[0]);
 result=result && !sphere_inside_plane(center,radius,planes[1]);
 result=result && !sphere_inside_plane(center,radius,planes[2]);
 result=result && !sphere_inside_plane(center,radius,planes[3]);
 return result;
}
struct Aabb {
 float3 c;
 float3 e;
};
bool intersect_aabb(Aabb a,Aabb b) {
 return all(abs(a.c-b.c)<=a.e+b.e);
}
Aabb aabb_from_min_max(float3 lo,float3 hi) {
 let c=(lo+hi)*0.5;
 return Aabb(c,abs(hi-c));
}
Aabb aabb_transform(Aabb aabb,float4x4 m) {
 let lo=aabb.c-aabb.e;
 let hi=aabb.c+aabb.e;
 var a=float3(1000000.);
 var b=float3(-1000000.);
 for(var i=0u;i<PROBE_CULLING_CORNERS;i++) {
  let corner=select(bool3((i&1u)!=0u,(i&2u)!=0u,(i&4u)!=0u), hi, lo);
  let p=(mul(float4(corner,1.), m)).xyz;
  a=min(a,p);
  b=max(b,p);
 }
 return aabb_from_min_max(a,b);
}

[shader("compute")]
[numthreads(8,8,1)]
void main(uint3 gid : SV_GroupID,uint3 dtid : SV_DispatchThreadID,uint group_index : SV_GroupIndex) {
 let dim=textureDimensions(depth);
 let dim_rcp=1./float2(dim);
 if (group_index<BUCKETS) {
  tile[group_index].store(0u);
 }
 if (group_index==0u) {
  min_depth.store(0xffffffffu);
  max_depth.store(0u);
  depth_mask.store(0u);
 }
 // Min and max depth in the tile.
 float depths[16] = {};
 var depth_min_unrolled=1.;
 var depth_max_unrolled=0.;
 for(var g=0u;g<GRANULARITY*GRANULARITY;g++) {
  let pixel=min(dtid.xy*GRANULARITY+uint2(g%GRANULARITY,g/GRANULARITY),dim-1u);
  depths[g]=depth[int2(pixel)];
  if (depths[g]>0.) {
   depth_min_unrolled=min(depth_min_unrolled,depths[g]);
   depth_max_unrolled=max(depth_max_unrolled,depths[g]);
  }
 }
 GroupMemoryBarrierWithGroupSync();
 min_depth.min(asuint(depth_min_unrolled));
 max_depth.max(asuint(depth_max_unrolled));
 GroupMemoryBarrierWithGroupSync();
 let geometry=max_depth.load()!=0u;
 // The frame's depths are not the camera's projection's (camera.z_near.y:
 // a view clipped at an oblique plane, whose device depth gives a view
 // depth only with its pixel): the tile takes the frustum's whole depth.
 let whole_depth=camera.z_near.y!=0.;
 // Reversed depth.
 var f_min_depth=saturate(asfloat(max_depth.load())+FLT_EPSILON);
 // The far bound stays finite under the infinite far plane.
 var f_max_depth=max(asfloat(min_depth.load())-FLT_EPSILON,FLT_EPSILON);
 if (whole_depth) {
  f_min_depth=1.;
  f_max_depth=FLT_EPSILON;
 }

 if (group_index==0u) {
  // View space frustum corners, near then far: top left, top right, bottom
  // left, bottom right.
  float3 view_space[PROBE_CULLING_CORNERS] = {};
  for(var i=0u;i<PROBE_CULLING_CORNERS;i++) {
   let corner=float2(gid.xy+float2(i&1u,(i>>1u)&1u))*float(BLOCKSIZE);
   view_space[i]=screen_to_view(float4(corner,select(i>=4u, f_max_depth, f_min_depth),1.),dim_rcp);
  }
  // Left, right, top, bottom.
  Plane planes[4]={compute_plane(view_space[2],view_space[0],view_space[4]), compute_plane(view_space[1],view_space[3],view_space[5]), compute_plane(view_space[0],view_space[1],view_space[4]), compute_plane(view_space[3],view_space[2],view_space[6]), };
  tile_planes={float4(planes[0].n,planes[0].d), float4(planes[1].n,planes[1].d), float4(planes[2].n,planes[2].d), float4(planes[3].n,planes[3].d), };
  // An AABB around the min-max depth bounds for tighter culling; the
  // frustum is asymmetric, so it takes every corner.
  var min_aabb=float3(10000000.);
  var max_aabb=float3(-10000000.);
  for(var i=0u;i<PROBE_CULLING_CORNERS;i++) {
   min_aabb=min(min_aabb,view_space[i]);
   max_aabb=max(max_aabb,view_space[i]);
  }
  let box=aabb_transform(aabb_from_min_max(min_aabb,max_aabb),camera.inverse_view);
  tile_box={box.c, box.e};
  tile_depths=float2(view_space[0].z,view_space[4].z);
 }
 GroupMemoryBarrierWithGroupSync();
 Plane planes[4]={Plane(tile_planes[0].xyz,tile_planes[0].w), Plane(tile_planes[1].xyz,tile_planes[1].w), Plane(tile_planes[2].xyz,tile_planes[2].w), Plane(tile_planes[3].xyz,tile_planes[3].w), };
 let group_aabb_ws=Aabb(tile_box[0],tile_box[1]);
 let min_depth_vs=tile_depths.x;
 let max_depth_vs=tile_depths.y;
 let near_clip_vs=camera.z_near.x;

 // Occupied slices of 32 between the depth bounds, in view space.
 let depth_range_recip=31./(max_depth_vs-min_depth_vs);
 var depth_mask_unrolled=0u;
 if (whole_depth) {
  depth_mask_unrolled=0xffffffffu;
 }
 for(var g=0u;g<GRANULARITY*GRANULARITY;g++) {
  if (depths[g]>0. && !whole_depth) {
   let real_depth_vs=view_depth(depths[g]);
   let cell=uint(clamp(floor((real_depth_vs-min_depth_vs)*depth_range_recip),0.,31.));
   depth_mask_unrolled|=1u<<cell;
  }
 }
 depth_mask.or(depth_mask_unrolled);
 GroupMemoryBarrierWithGroupSync();
 let occupied=depth_mask.load();

 if (geometry) {
  // At most the collection's probes, so the loop ends whatever the count
  // says.
  let probes=min(collection[0].counts.x,MAX_PROBES);
  for(var i=group_index;i<probes;i+=THREADSIZE*THREADSIZE) {
   let probe=collection[0].probes[i];
   let center=(mul(float4(probe.sphere.xyz,1.), camera.view)).xyz;
   let radius=probe.sphere.w;
   if (sphere_inside_frustum(center,radius,planes,near_clip_vs,max_depth_vs)) {
    // The tile's world-space AABB in the space of the probe's influence box.
    let b=aabb_transform(group_aabb_ws,probe.world_to_local);
    let a=aabb_from_min_max(probe.influence_min.xyz,probe.influence_max.xyz);
    if (intersect_aabb(a,b) && (occupied&construct_entity_mask(min_depth_vs,depth_range_recip,center.z,radius))!=0u) {
     tile[i/PROBE_BUCKET_PROBES].or(1u<<(i%PROBE_BUCKET_PROBES));
    }
   }
  }
 }
 GroupMemoryBarrierWithGroupSync();
 let tiles_x=(dim.x+BLOCKSIZE-1u)/BLOCKSIZE;
 if (group_index<BUCKETS) {
  tiles[(gid.y*tiles_x+gid.x)*BUCKETS+group_index]=tile[group_index].load();
 }
}
