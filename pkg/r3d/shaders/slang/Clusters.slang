// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
[[vk::binding(0, 7)]] StructuredBuffer<uint> sgl_sizes;
// A view's clusters: which scene lights and decals reach each part of it
// (view::clusters), and the lookup of the cluster that holds a point. Reads
// `view` and `clusters`. Rust mirror of ClusterGrid and the layout's
// constants: shading/clusters.rs.
//
// A camera's clusters are its screen's tiles of CLUSTER_TILE_SIZE pixels,
// which the light culling stage fills on the GPU from the camera's depth
// (stages/light_culling.wgsl), after Wicked Engine 4323a33's tiled culling
// (shaders/lightCullingCS.hlsl, MIT, ../../LICENSE-wicked.txt): each tile
// holds two lists, the lights and decals that reach its frustum, and those
// of them that also reach its opaque pixels' depths, Harada's 2.5D culling
// (Harada, McKee and Yang, "Forward+", SIGGRAPH Asia 2012). Wicked's
// shading takes the second list in an opaque pass and the first in a
// transparent one; here the lookup chooses by the point itself: the second
// where the point's depth falls in a slice of the tile that holds an opaque
// pixel, which holds every light and decal reaching any point there, and
// the first anywhere else, in front of the opaque surfaces (blended draws,
// the fog's froxels) or behind them (a froxel a neighbouring column reads).
// A probe capture's or a ray hit's clusters are one list.
//
// A world-space grid of cubic cells (view::clusters's WorldGrid), which a
// voxel face takes, as Godot's SDFGI bins its probes' lights
// in a world-space grid (practice only).
struct ClusterGrid {
 // A camera's tiles along x and y, or a world grid's cells along x, y and
 // z; 1 along an axis the clusters do not split.
 uint3 dimensions;
 // How a point finds its cluster: CLUSTER_LIST, CLUSTER_TILES or
 // CLUSTER_WORLD, or a depth-sliced camera (CLUSTER_FRUSTUM).
 uint kind;
 // World grid origin and inverse side, or near/far and log depth scale.
 float4 factors;
};

// A camera's tiles (stages/light_culling.wgsl).
static const uint CLUSTER_TILES=1u;
// A world-space grid: its cells, x fastest, then one cluster for a point
// outside them, which lists every light and decal that reaches their box.
static const uint CLUSTER_WORLD=2u;
static const uint CLUSTER_FRUSTUM=3u;
// A view's clusters. `data` holds, for a list or a world grid, each
// cluster's header of CLUSTER_HEADER_WORDS in grid order: the offset in
// `data` of its first item, its light count and its decal count. The
// clusters' items follow, each cluster's lights then its decals.
//
// A camera's tiles hold, from data's start: the header of the view's
// candidates, every light and decal its frustum may hold (lights then
// decals), whose first item is CLUSTER_HEADER_WORDS; the
// candidates; each tile's CLUSTER_TILE_WORDS, row by row: the header of
// its depth-masked list, the header of its frustum list, the view depth
// where its slices begin, the slices per metre (both as f32 bits) and the
// slices holding an opaque pixel, bit s for slice s; then the tiles'
// items. A tile whose lists did not fit takes the candidates for both.

static const uint CLUSTER_HEADER_WORDS=3u;
// The most lights and decals a cluster lists (shading::clusters::
// CLUSTER_MOST_ITEMS), which view::clusters packs no more than, and a
// camera's candidates number no more than.
static const uint CLUSTER_MOST_ITEMS=8192u;
// A camera's tiles' side in pixels (shading::clusters::CLUSTER_TILE_SIZE).
static const uint CLUSTER_TILE_SIZE=32u;
// The words of a camera's tile in Clusters::data.
static const uint CLUSTER_TILE_SLICE_START=2u*CLUSTER_HEADER_WORDS;
static const uint CLUSTER_TILE_SLICE_SCALE=CLUSTER_TILE_SLICE_START+1u;
static const uint CLUSTER_TILE_OCCUPANCY=CLUSTER_TILE_SLICE_SCALE+1u;
static const uint CLUSTER_TILE_WORDS=CLUSTER_TILE_OCCUPANCY+1u;
// The depth slices of a camera's tile, the bits of its occupancy word.
static const uint CLUSTER_TILE_SLICES=32u;
// Items from `first` in clusters.data, lights followed by decals.
struct ClusterRange {
 uint first;
 uint lights;
 uint decals;
};
// The cluster of a world grid that holds a point at `position`: its cell,
// or the cluster after them where it lies outside them (or is not a
// number).
uint cluster_world_index(float3 position) {
 let grid=clusterGrid();
 let cell=floor((position-grid.factors.xyz)*grid.factors.w);
 if (all(cell>=float3(0.)) && all(cell<float3(grid.dimensions))) {
  let at=uint3(cell);
  return (at.z*grid.dimensions.y+at.y)*grid.dimensions.x+at.x;
 }
 return grid.dimensions.x*grid.dimensions.y*grid.dimensions.z;
}
// The range of the header at `at` in clusters.data: at most
// CLUSTER_MOST_ITEMS items, all within clusters.data, so a loop over them
// ends whatever the header says; none for a header past its end.
ClusterRange cluster_header_range(uint at) {
 let length=clustersCount();
 if (at>=length || length-at<CLUSTER_HEADER_WORDS) {
  return ClusterRange(0u,0u,0u);
 }
 let first=min(clusters[8u+at],length);
 let room=min(length-first,CLUSTER_MOST_ITEMS);
 let light_count=min(clusters[8u+at+1u],room);
 return ClusterRange(first,light_count,min(clusters[8u+at+2u],room-light_count));
}
// Where a camera's tiles' words begin: after the candidates.
uint cluster_tiles_start_of(ClusterRange candidates) {
 return candidates.first+candidates.lights+candidates.decals;
}
uint cluster_tiles_start() {
 return cluster_tiles_start_of(cluster_header_range(0u));
}
// The lights and decals that reach a point at `position`, seen at a
// camera's `pixel`: its tile's depth-masked list where its view depth falls
// in a slice holding an opaque pixel, else the tile's frustum list.
// Clamps lights and decals to zero whenever the current frame's candidate
// header holds none of that kind, so skipping the preliminary sky-depth cull
// when no decal survives view-frustum culling can never leak stale tile
// decal counts from a prior frame.
ClusterRange cluster_tile_range(float3 position,float2 pixel) {
 let candidates=cluster_header_range(0u);
 let grid=clusterGrid();
 let tile=min(uint2(max(pixel,float2(0.))/float(CLUSTER_TILE_SIZE)),max(grid.dimensions.xy,uint2(1u))-uint2(1u));
 let at=cluster_tiles_start_of(candidates)+(tile.y*grid.dimensions.x+tile.x)*CLUSTER_TILE_WORDS;
 let length=clustersCount();
 if (at>=length || length-at<CLUSTER_TILE_WORDS) {
  return ClusterRange(0u,0u,0u);
 }
 let depth=-(mul(float4(position,1.), view.view)).z;
 let slice=(depth-asfloat(clusters[8u+at+CLUSTER_TILE_SLICE_START]))*asfloat(clusters[8u+at+CLUSTER_TILE_SLICE_SCALE]);
 // A point that is not a number takes the frustum list.
 let occupied=slice>=0. && slice<float(CLUSTER_TILE_SLICES)
  && ((clusters[8u+at+CLUSTER_TILE_OCCUPANCY]>>uint(slice))&1u)!=0u;
 var range=cluster_header_range(at+select(occupied, 0u, CLUSTER_HEADER_WORDS));
 range.lights=select(candidates.lights>0u, range.lights, 0u);
 range.decals=select(candidates.decals>0u, range.decals, 0u);
 return range;
}
// The lights and decals that reach a point at `position`, seen at the
// view's `pixel` (ignored but by a camera's tiles): at most
// CLUSTER_MOST_ITEMS of them, all within clusters.data, so a loop over them
// ends whatever the header says.
ClusterRange cluster_range(float3 position,float2 pixel) {
 let grid=clusterGrid();
 if (grid.kind==CLUSTER_TILES) {
  return cluster_tile_range(position,pixel);
 }
 if (grid.kind==CLUSTER_FRUSTUM) {
  let depth=-mul(float4(position,1.),view.view).z;
  if (depth<grid.factors.x || depth>grid.factors.y) {
   return ClusterRange(0u,0u,0u);
  }
  let tile=min(uint2(max(pixel,float2(0.))/float(CLUSTER_TILE_SIZE)),grid.dimensions.xy-1u);
  let z=min(uint(log2(depth/grid.factors.x)*grid.factors.z),grid.dimensions.z-1u);
  return cluster_header_range(((z*grid.dimensions.y+tile.y)*grid.dimensions.x+tile.x)*CLUSTER_HEADER_WORDS);
 }
 return cluster_volume_range(position);
}
ClusterRange cluster_volume_range(float3 position) {
 if (clusterGrid().kind==CLUSTER_WORLD) {
  return cluster_header_range(cluster_world_index(position)*CLUSTER_HEADER_WORDS);
 }
 return cluster_header_range(0u);
}
// The light or decal index at `at` in clusters.data.
uint cluster_item(uint at) {
 return clusters[8u+at];
}

ClusterGrid clusterGrid() {
 return ClusterGrid(uint3(clusters[0], clusters[1], clusters[2]), clusters[3],
                    asfloat(uint4(clusters[4], clusters[5], clusters[6], clusters[7])));
}

uint clustersCount() {
 __target_switch {
  case metal: return sgl_sizes[0] > 32u ? (sgl_sizes[0] - 32u) / 4u : 0u;
  default:
   uint count, stride;
   clusters.GetDimensions(count, stride);
   return count > 8u ? count - 8u : 0u;
 }
}
