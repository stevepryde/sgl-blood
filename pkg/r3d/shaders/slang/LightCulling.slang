// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "LightRecords.slang"
#include "DecalRecords.slang"
#include "Clusters.slang"

// Light culling: a camera's tiles of CLUSTER_TILE_SIZE pixels (clusters.wgsl),
// each listing the candidates (every light and decal whose bounds reach the
// camera's frustum, view::clusters) that reach it. One workgroup a tile, an
// invocation a square of CULL_GRANULARITY pixels a side, as Wicked's.
// Ported from Wicked Engine 4323a33's tiled light
// culling (shaders/lightCullingCS.hlsl, MIT, ../../LICENSE-wicked.txt): the
// tile's nearest and farthest opaque depth from the camera's depth, the 32
// equal slices between them that hold an opaque pixel (its ADVANCED 2.5D
// mask, after Harada, McKee and Yang's Forward+, SIGGRAPH Asia 2012), and
// each candidate tested against the tile's frustum, for its first list
// (Wicked's transparent list), and against the box about the tile's
// frustum between those depths and the occupied slices, for its second
// (Wicked's opaque list).
//
// Where it differs from Wicked, and why:
// - Each tile writes lists of indices, in clusters.wgsl's contract
//   (lights then decals), where Wicked writes a bit for each
//   of the frame's at most 256 entities: a scene's candidates number up to
//   CLUSTER_MOST_ITEMS. The bits are kept in the workgroup, counted word by
//   word and written in the candidates' order where one atomic add
//   on the frame's allocator places the tile's two lists; a tile they do
//   not fit takes the candidates whole for both.
// - The frustum list has no far plane, where Wicked's ends at the tile's
//   farthest depth: the fog's froxel columns are read as deep as the
//   columns beside them (D-179), past their own tile's farthest pixel.
// - A tile's planes are widened by CULL_GUARD_PIXELS and take the frame's
//   jitter off its raster pixels, so the frustum holds every point a pixel
//   of the tile shades.
// - Spots use the minimum enclosing sphere of their spherical sector.
//   Cone and rectangle support refine the frustum list. For opaque pixels,
//   restrict the box to overlapping occupied slices before Wronski's
//   cone test ("Cull that cone", 2016) and the axial plane test.
// - A decal is its own box (the separating axis test of two boxes,
//   Gottschalk, Lin and Manocha's OBBTree; Ericson, Real-Time Collision
//   Detection 4.4.1, 5.2.3), against each plane of the tile's frustum and
//   against its box, where Wicked tests a sphere about it against the
//   frustum and the tile's box in the decal's space against its unit box.
// - A tile's slices span its opaque depths in view depth, a little past the
//   farthest so it lies within the last, and the tile keeps where they
//   begin and their scale, so the lookup finds a point's slice as the
//   culling does (clusters.wgsl cluster_tile_range).
[[vk::binding(0, 0)]] ConstantBuffer<View> view;
[[vk::binding(1, 0)]] DepthTexture2D depth;
[[vk::binding(2, 0)]] StructuredBuffer<Light> lights;
[[vk::binding(3, 0)]] StructuredBuffer<Decal> decals;
[[vk::binding(4, 0)]] RWStructuredBuffer<uint> clusters;
// The tiles' items placed so far this pass, cleared before it.
[[vk::binding(5, 0)]] RWStructuredBuffer<Atomic<uint>> allocated;

// The invocations along a side of a tile's workgroup, and the pixels along
// a side of the square each takes (Wicked's TILED_CULLING_THREADSIZE and
// TILED_CULLING_GRANULARITY): a few atomics and fewer, cheaper barriers a
// tile, where an invocation a pixel cost the tile's setup more than its
// tests.
static const uint CULL_SIDE=8u;
static const uint CULL_GRANULARITY=CLUSTER_TILE_SIZE/CULL_SIDE;
static const uint CULL_PIXELS=CULL_GRANULARITY*CULL_GRANULARITY;
static const uint CULL_THREADS=CULL_SIDE*CULL_SIDE;
// Words of a tile's bits, one a candidate.
static const uint CULL_WORDS=CLUSTER_MOST_ITEMS/32u;
// Rounds of the candidate walk, each invocation testing one candidate a
// round: CLUSTER_MOST_ITEMS in all (AR-12).
static const uint CULL_ROUNDS=CLUSTER_MOST_ITEMS/CULL_THREADS;
// Pixels a tile's frustum is widened by on each side: a point a pixel
// shades lies on its ray, within the tile, and a froxel's sample within
// a pixel of it.
static const float CULL_GUARD_PIXELS=1.;
// The share of its farthest opaque depth a tile's slices reach past it, so
// a point there, its depth found from its position rather than the depth
// target, lies within the last slice: depth's f32 rounding is a few
// millionths.
static const float CULL_SLICE_SPARE=1e-5;
// A candidate's bounds are widened by this share of its distance and size,
// against the view transform's rounding: a millimetre at 100 m.
static const float CULL_MARGIN=1e-5;
// No room for a tile's lists.
static const uint CULL_UNPLACED=0xffffffffu;

groupshared Atomic<uint> nearest;
groupshared Atomic<uint> farthest;
groupshared Atomic<uint> occupied;
// The candidates that reach the tile's box and slices, and its frustum.
groupshared Atomic<uint> masked_bits[CULL_WORDS];
groupshared Atomic<uint> frustum_bits[CULL_WORDS];
// The two's bits in the words before each word.
groupshared uint masked_sums[CULL_WORDS];
groupshared uint frustum_sums[CULL_WORDS];
// Where the tile's two lists begin in clusters.data, or CULL_UNPLACED.
groupshared uint masked_start;
groupshared uint frustum_start;

// The unjittered device position of the raster pixel position `pixel`.
float2 cull_ndc(float2 pixel) {
 let raster=float2(pixel.x/view.viewport.x*2.-1.,1.-pixel.y/view.viewport.y*2.);
 // Raster offsets clip xy by 2 jitter w (vertex.wgsl).
 return raster-2.*view.jitter;
}
// The view-space point at device position `ndc` and view depth `distance`
// under the view's projection, which has no skew and whose w is
// independent of x and y (perspective or orthographic, offset or clipped
// at an oblique near plane, whose z row alone differs).
float3 cull_view_point(float2 ndc,float distance) {
 let p=view.projection;
 let z=-distance;
 let w=p[2][3]*z+p[3][3];
 return float3((ndc.x*w-p[2][0]*z-p[3][0])/p[0][0],(ndc.y*w-p[2][1]*z-p[3][1])/p[1][1],z);
}
// The view-space plane of the points whose device x (`axis` 0) or y (1)
// is at least `at` (`sign` 1) or at most `at` (-1), normalised: Gribb and
// Hartmann's planes from the projection's rows.
float4 cull_plane(uint axis,float at,float sign) {
 let p=view.projection;
 let row=float4(p[0][axis],p[1][axis],p[2][axis],p[3][axis]);
 let w=float4(p[0][3],p[1][3],p[2][3],p[3][3]);
 let plane=sign*(row-at*w);
 return plane/length(plane.xyz);
}
// A tile's frustum, its box between its slices' ends and its slices.
struct CullTile {
 float4 planes[4];
 // Whether it holds an opaque pixel; the box and slices are its.
 bool opaque;
 float3 box_center;
 float3 box_half;
 float3 near_low;
 float3 near_high;
 float3 far_low;
 float3 far_high;
 float inv_extent;
 float inv_scale;
 float spare;
 float near;
 float scale;
 uint occupancy;
};
// What a candidate reaches: the tile's frustum, and its box and slices.
struct CullReach {
 bool frustum;
 bool masked;
};
// The slices from view depth `low` to `high`, as bits.
uint cull_slices(CullTile tile,float low,float high) {
 let first=(low-tile.near)*tile.scale;
 let last=(high-tile.near)*tile.scale;
 let slices=float(CLUSTER_TILE_SLICES);
 if (last<0. || first>=slices) {
  return 0u;
 }
 let begin=uint(clamp(first,0.,slices-1.));
 let end=uint(clamp(last,0.,slices-1.));
 return (0xffffffffu>>(CLUSTER_TILE_SLICES-1u-(end-begin)))<<begin;
}
// Whether a view-space sphere reaches the tile's frustum.
bool cull_sphere_frustum(CullTile tile,float3 center,float radius) {
 var inside=true;
 for(var plane=0u;plane<4u;plane++) {
  inside=inside && dot(tile.planes[plane].xyz,center)+tile.planes[plane].w>-radius;
 }
 return inside;
}
// A light past the scene's records is listed.
CullReach cull_light(CullTile tile,uint index) {
 if (index>=lightsCount()) {
  return CullReach(true,true);
 }
 let light=lights[index];
 let spot=light.shape==LIGHT_PUNCTUAL && light.spot_scale>0.;
 // Filament's spot offset is -cos(outer) times its scale.
 let outer_cos=select(spot, -light.spot_offset/max(light.spot_scale,1e-30), 0.);
 let outer_sin=sqrt(max(1.-outer_cos*outer_cos,0.));
 var center=light.position;
 var radius=light.range;
 // Match light_coverage on the host. Above 45 degrees the rim alone
 // determines the sphere, otherwise the apex is on it as well.
 if (spot && outer_cos>=0.70710678) {
  radius=.5*light.range/outer_cos;
  center+=light.direction*radius;
 } else if (spot && outer_cos>0.) {
  center+=light.direction*(light.range*outer_cos);
  radius=light.range*outer_sin;
 }
 let view_center=(mul(float4(center,1.),view.view)).xyz;
 radius+=CULL_MARGIN*(length(view_center)+radius);
 if (!cull_sphere_frustum(tile,view_center,radius)) {
  return CullReach(false,false);
 }
 let shaped=spot || light.shape==LIGHT_RECT;
 var apex=float3(0.);
 var axis=float3(0.);
 var cone_margin=0.;
 if (shaped) {
  apex=(mul(float4(light.position,1.),view.view)).xyz;
  axis=normalize((mul(float4(light.direction,0.),view.view)).xyz);
  cone_margin=CULL_MARGIN*(length(apex)+light.range);
  let c=select(spot,outer_cos,0.);
  let s=select(spot,outer_sin,1.);
  for(var plane=0u;plane<4u;plane++) {
   let n=tile.planes[plane].xyz;
   let d=dot(axis,n);
   let support=select(d>=c,1.,max(0.,d*c+sqrt(max(1.-d*d,0.))*s));
   if (dot(n,apex)+tile.planes[plane].w+light.range*support<=-cone_margin) {
    return CullReach(false,false);
   }
  }
 }
 if (!tile.opaque) { return CullReach(true,false); }
 let occ=cull_slices(tile,-view_center.z-radius,-view_center.z+radius)&tile.occupancy;
 if (occ==0u) { return CullReach(true,false); }
 let s0=float(firstbitlow(occ));
 let s1=float(uint(firstbithigh(occ))+1u);
 let t0=saturate((s0*tile.inv_scale-tile.spare)*tile.inv_extent);
 let t1=saturate((s1*tile.inv_scale+tile.spare)*tile.inv_extent);
 let low0=lerp(tile.near_low,tile.far_low,t0);
 let low1=lerp(tile.near_low,tile.far_low,t1);
 let high0=lerp(tile.near_high,tile.far_high,t0);
 let high1=lerp(tile.near_high,tile.far_high,t1);
 let sub_low=min(low0,low1);
 let sub_high=max(high0,high1);
 let sub_center=(sub_low+sub_high)*.5;
 let sub_half=(sub_high-sub_low)*.5;
 let outside=max(abs(view_center-sub_center)-sub_half,float3(0.));
 var masked=dot(outside,outside)<=radius*radius;
 if (masked && shaped) {
  let toward=sub_center-apex;
  let along=dot(toward,axis);
  if ((spot && outer_cos>=0.) || light.shape==LIGHT_RECT) {
   masked=along+dot(abs(axis),sub_half)>-cone_margin;
  }
  if (masked && spot) {
   let sub_radius=length(sub_half)+cone_margin;
   let closest=outer_cos*sqrt(max(dot(toward,toward)-along*along,0.))-along*outer_sin;
   masked=closest<=sub_radius && along<=sub_radius+light.range && along>=-sub_radius;
  }
 }
 return CullReach(true,masked);
}
// Whether `axis` separates the tile's box from a view-space box about
// `center` with half extents `axes` (a column an axis): the boxes'
// projections on it do not overlap. Any length of `axis` gives the same
// answer, and a zero one separates nothing.
bool cull_separates(CullTile tile,float3 center,float3x3 axes,float3 axis) {
 let reach=dot(tile.box_half,abs(axis))+abs(dot(axes[0],axis))+abs(dot(axes[1],axis))+abs(dot(axes[2],axis));
 return abs(dot(center-tile.box_center,axis))>reach;
}
// A decal's reach: its box in the frustum, each plane's half-space
// reaching it, and in the tile's box, no axis of either nor any cross
// product of an axis of each separating them, and in an occupied slice. A
// decal past the scene's records is listed.
CullReach cull_decal(CullTile tile,uint index) {
 if (index>=decalsCount()) {
  return CullReach(true,true);
 }
 let decal=decals[index];
 // Its decal space (shading/decals.rs DecalRecord::new): x and z across
 // the box from 0 to 1, y over its half height, along its unit axes.
 let rows=transpose(decal.decal_from_world);
 let scales=float3(dot(rows[0].xyz,decal.x_axis),dot(rows[1].xyz,decal.y_axis),dot(rows[2].xyz,decal.z_axis));
 let local_center=(float3(.5,0.,.5)-float3(rows[0].w,rows[1].w,rows[2].w))/scales;
 let world_center=decal.x_axis*local_center.x+decal.y_axis*local_center.y+decal.z_axis*local_center.z;
 let extents=float3(.5,1.,.5)/scales;
 let to_view=float3x3(view.view[0].xyz,view.view[1].xyz,view.view[2].xyz);
 let center=(mul(float4(world_center,1.), view.view)).xyz;
 let padded=extents+CULL_MARGIN*(length(center)+max(max(extents.x,extents.y),extents.z));
 var axes=float3x3(mul(decal.x_axis,to_view)*padded.x,mul(decal.y_axis,to_view)*padded.y,mul(decal.z_axis,to_view)*padded.z);
 var inside=true;
 for(var plane=0u;plane<4u;plane++) {
  let normal=tile.planes[plane].xyz;
  let extent=abs(dot(axes[0],normal))+abs(dot(axes[1],normal))+abs(dot(axes[2],normal));
  inside=inside && dot(normal,center)+tile.planes[plane].w>-extent;
 }
 if (!inside) {
  return CullReach(false,false);
 }
 let depth_extent=abs(axes[0].z)+abs(axes[1].z)+abs(axes[2].z);
 if (!tile.opaque || (cull_slices(tile,-center.z-depth_extent,-center.z+depth_extent)&tile.occupancy)==0u) {
  return CullReach(true,false);
 }
 var overlaps=true;
 for(var axis=0u;axis<3u;axis++) {
  var along=float3(0.);
  along[axis]=1.;
  overlaps=overlaps && !cull_separates(tile,center,axes,along) && !cull_separates(tile,center,axes,axes[axis]);
  for(var other=0u;other<3u;other++) {
   // Edge pairs. A pair near parallel is left out, which can only keep
   // the decal: its face axes already test that direction.
   let edge=cross(along,normalize(axes[other]));
   if (dot(edge,edge)>1e-6) {
    overlaps=overlaps && !cull_separates(tile,center,axes,edge);
   }
  }
 }
 return CullReach(true,overlaps);
}
// The candidates the tile's frustum list (`frustum`) or masked list holds
// before candidate `at`, of `count`, of `total`: the bits of the words
// before its word and its word's bits below it.
uint cull_before(bool frustum,uint at,uint count,uint total) {
 if (at>=count) {
  return total;
 }
 let word=at/32u;
 let bits=select(frustum, frustum_bits[word].load(), masked_bits[word].load());
 let sum=select(frustum, frustum_sums[word], masked_sums[word]);
 return sum+countbits(bits&((1u<<(at%32u))-1u));
}
// Write the first item and counts of lights and decals in the list.
void cull_header(uint at,uint first,uint light_count,uint total) {
 clusters[8u+at]=first;
 clusters[8u+at+1u]=light_count;
 clusters[8u+at+2u]=total-light_count;
}
// The items of a tile's word `word` of `bits`, from `at` on.
void cull_write(uint candidates,uint word,uint bits,uint at) {
 var remaining=bits;
 var to=at;
 for(var bit=0u;bit<32u;bit++) {
  if (remaining==0u) {
   break;
  }
  clusters[8u+to]=clusters[8u+candidates+word*32u+firstbitlow(remaining)];
  to++;
  remaining&=remaining-1u;
 }
}
[shader("compute")]
[numthreads(CULL_SIDE,CULL_SIDE,1)]
void cull(uint3 group : SV_GroupID,uint3 local : SV_GroupThreadID,uint index : SV_GroupIndex) {
 for(var word=index;word<CULL_WORDS;word+=CULL_THREADS) {
  masked_bits[word].store(0u);
  frustum_bits[word].store(0u);
 }
 if (index==0u) {
  nearest.store(asuint(SCENE_DEPTH_FAR));
  farthest.store(0u);
  occupied.store(0u);
 }
 GroupMemoryBarrierWithGroupSync();
 // This invocation's pixels' view depths, -1 at the sky and outside the
 // render, and the nearest and farthest of them.
 float distances[CULL_PIXELS] = {};
 var low=SCENE_DEPTH_FAR;
 var high=0.;
 for(var at=0u;at<CULL_PIXELS;at++) {
  let pixel=group.xy*CLUSTER_TILE_SIZE+local.xy*CULL_GRANULARITY+uint2(at%CULL_GRANULARITY,at/CULL_GRANULARITY);
  distances[at]=-1.;
  if (all(pixel<textureDimensions(depth)) && all(float2(pixel)<view.viewport)) {
   let z=depth[pixel];
   let ndc=cull_ndc(float2(pixel)+.5);
   let distance=projected_view_depth(view.projection,z,view_oblique_depth(view.projection,ndc));
   if (distance>=0. && distance<SCENE_DEPTH_FAR) {
    distances[at]=distance;
    low=min(low,distance);
    high=max(high,distance);
   }
  }
 }
 if (low<SCENE_DEPTH_FAR) {
  // Positive floats order as their bits.
  nearest.min(asuint(low));
  farthest.max(asuint(high));
 }
 GroupMemoryBarrierWithGroupSync();
 CullTile tile = {};
 let near=asfloat(nearest.load());
 let far=asfloat(farthest.load());
 tile.opaque=near<SCENE_DEPTH_FAR;
 let spare=far*CULL_SLICE_SPARE+1e-6;
 tile.near=select(tile.opaque, max(near-spare,0.), 0.);
 let extent=select(tile.opaque, far+spare-tile.near, 1.);
 tile.scale=select(tile.opaque, float(CLUSTER_TILE_SLICES)/extent, 0.);
 var slices=0u;
 for(var at=0u;at<CULL_PIXELS;at++) {
  if (distances[at]>=0.) {
   slices|=1u<<min(uint((distances[at]-tile.near)*tile.scale),CLUSTER_TILE_SLICES-1u);
  }
 }
 if (slices!=0u) {
  occupied.or(slices);
 }
 // The frustum of the tile's pixels, widened by the guard, and the box
 // about it between its slices' ends.
 let side=float(CLUSTER_TILE_SIZE);
 let low_ndc=cull_ndc(float2(group.xy)*side-CULL_GUARD_PIXELS);
 let high_ndc=cull_ndc((float2(group.xy)+1.)*side+CULL_GUARD_PIXELS);
 tile.planes[0]=cull_plane(0u,low_ndc.x,1.);
 tile.planes[1]=cull_plane(0u,high_ndc.x,-1.);
 tile.planes[2]=cull_plane(1u,high_ndc.y,1.);
 tile.planes[3]=cull_plane(1u,low_ndc.y,-1.);
 tile.inv_extent=1./extent;
 tile.inv_scale=extent/float(CLUSTER_TILE_SLICES);
 tile.spare=spare;
 // With no xy skew, opposite corners give both extrema on each plane.
 let near_a=cull_view_point(low_ndc,tile.near);
 let near_b=cull_view_point(high_ndc,tile.near);
 let far_a=cull_view_point(low_ndc,tile.near+extent);
 let far_b=cull_view_point(high_ndc,tile.near+extent);
 tile.near_low=min(near_a,near_b);
 tile.near_high=max(near_a,near_b);
 tile.far_low=min(far_a,far_b);
 tile.far_high=max(far_a,far_b);
 let box_low=min(tile.near_low,tile.far_low);
 let box_high=max(tile.near_high,tile.far_high);
 tile.box_center=(box_low+box_high)*.5;
 tile.box_half=(box_high-box_low)*.5;
 GroupMemoryBarrierWithGroupSync();
 tile.occupancy=occupied.load();
 // Each invocation tests every CULL_THREADS-th candidate.
 let candidates=cluster_header_range(0u);
 let lights_end=candidates.lights;
 let count=lights_end+candidates.decals;
 for(var round=0u;round<CULL_ROUNDS;round++) {
  let at=round*CULL_THREADS+index;
  if (at>=count) {
   break;
  }
  let item=clusters[8u+candidates.first+at];
  CullReach reach = {};
  if (at<lights_end) {
   reach=cull_light(tile,item);
  } else {
   reach=cull_decal(tile,item);
  }
  if (reach.frustum) {
   frustum_bits[at/32u].or(1u<<(at%32u));
  }
  if (reach.masked && reach.frustum) {
   masked_bits[at/32u].or(1u<<(at%32u));
  }
 }
 GroupMemoryBarrierWithGroupSync();
 // The candidates' words, and the bits before each.
 let words=(count+31u)/32u;
 if (index==0u) {
  var masked_count=0u;
  var frustum_count=0u;
  for(var word=0u;word<CULL_WORDS;word++) {
   if (word>=words) {
    break;
   }
   masked_sums[word]=masked_count;
   frustum_sums[word]=frustum_count;
   masked_count+=countbits(masked_bits[word].load());
   frustum_count+=countbits(frustum_bits[word].load());
  }
  let grid=clusterGrid();
  let tiles_start=cluster_tiles_start();
  let header=tiles_start+(group.y*grid.dimensions.x+group.x)*CLUSTER_TILE_WORDS;
  let items_start=tiles_start+grid.dimensions.x*grid.dimensions.y*CLUSTER_TILE_WORDS;
  let length=clustersCount();
  let total=masked_count+frustum_count;
  let room=select(length>items_start, length-items_start, 0u);
  var start=CULL_UNPLACED;
  if (total==0u) {
   start=items_start;
  } else {
   let at=allocated[0].add(total);
   if (at<=room && total<=room-at) {
    start=items_start+at;
   }
  }
  masked_start=start;
  frustum_start=select(start==CULL_UNPLACED, CULL_UNPLACED, start+masked_count);
  if (header<length && length-header>=CLUSTER_TILE_WORDS) {
   if (start==CULL_UNPLACED) {
    // No room: the candidates for both lists, and no slice occupied.
    cull_header(header,candidates.first,lights_end,count);
    cull_header(header+CLUSTER_HEADER_WORDS,candidates.first,lights_end,count);
    clusters[8u+header+CLUSTER_TILE_OCCUPANCY]=0u;
   } else {
    cull_header(header,start,cull_before(false,lights_end,count,masked_count),masked_count);
    cull_header(header+CLUSTER_HEADER_WORDS,start+masked_count,cull_before(true,lights_end,count,frustum_count),frustum_count);
    clusters[8u+header+CLUSTER_TILE_OCCUPANCY]=tile.occupancy;
   }
   clusters[8u+header+CLUSTER_TILE_SLICE_START]=asuint(tile.near);
   clusters[8u+header+CLUSTER_TILE_SLICE_SCALE]=asuint(tile.scale);
  }
 }
 GroupMemoryBarrierWithGroupSync();
 let masked_at=masked_start;
 let frustum_at=frustum_start;
 if (masked_at!=CULL_UNPLACED) {
  for(var word=index;word<CULL_WORDS;word+=CULL_THREADS) {
   if (word>=words) {
    break;
   }
   cull_write(candidates.first,word,masked_bits[word].load(),masked_at+masked_sums[word]);
   cull_write(candidates.first,word,frustum_bits[word].load(),frustum_at+frustum_sums[word]);
  }
 }
}

uint lightsCount() {
 __target_switch {
  case metal: return sgl_sizes[1] / 128u;
  default:
   uint count, stride;
   lights.GetDimensions(count, stride);
   return count;
 }
}

uint decalsCount() {
 __target_switch {
  case metal: return sgl_sizes[2] / 192u;
  default:
   uint count, stride;
   decals.GetDimensions(count, stride);
   return count;
 }
}
