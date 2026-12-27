// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Environment specular for receivers without culled tiles (probe captures
// and ray hits): the probes listed in the receiver's cell of the collection's
// world grid (scene/probe_grid.rs), as Wicked Engine's surfel_raytraceCS.hlsl
// reads a ray hit's SurfelGridCell. A cell lists, in ascending order, every
// baked probe whose influence may reach it, so its walk and the live probes'
// add what walking every probe in order adds. Reads `collection`, whose
// `grid` holds it, and `baked`.

// Each cell's record in `collection.grid`, in words (scene/probe_grid.rs
// GridCell): its list's first index into the grid, and its probe count.
// Records run x fastest, then y, then z; the lists follow them.
static const uint PROBE_GRID_CELL_WORDS=2u;
static const uint PROBE_GRID_CELL_FIRST=0u;
static const uint PROBE_GRID_CELL_COUNT=1u;
// The receiver's cell record: its first word in the grid. None (-1)
// outside the grid.
int probe_grid_cell(float3 world) {
 let size=uint3(collection[8],collection[9],collection[10]);
 let cell=floor((world-probe_vector(4).xyz)*asfloat(collection[7]));
 if (!(all(cell>=float3(0.)) && all(cell<float3(size)))) {
  return -1;
 }
 let c=uint3(cell);
 return int((c.x+size.x*(c.y+size.y*c.z))*PROBE_GRID_CELL_WORDS);
}
EnvironmentSpecular collection_environment(float3 world,float3 direction,float rough,float scale,Texture2DArray<float4> sky,SamplerState filter_sampler,float rotation,float strength) {
 var sum=ProbeSum(float3(0.),0.);
#ifdef WORLD_TRACE
 if (!ray_probes_enabled) {
  return collection_resolve(sum,direction,rough,scale,sky,filter_sampler,rotation,strength);
 }
#endif
 let cell=probe_grid_cell(world);
 if (cell>=0) {
  let record=uint(cell);
  let length=probe_grid_length();
  if (length>=2u && record<=length-2u) {
   let first=collection[PROBE_GRID_START+record+PROBE_GRID_CELL_FIRST];
   // A cell names at most every probe of the collection, all within the
   // grid, so the loop ends whatever the cell says (AR-12).
   let count=min(min(collection[PROBE_GRID_START+record+PROBE_GRID_CELL_COUNT],MAX_PROBES),select(first<length, length-first, 0u));
   for(var i=0u;i<count;i++) {
    sum=collection_add(sum,collection[PROBE_GRID_START+first+i],world,direction,rough,filter_sampler);
   }
  }
 }
 // The live probes are in no cell, so one that moves rebuilds no grid: each
 // is tested in turn, MAX_LIVE_PROBES at most whatever the counts say
 // (AR-12), and none in a scene without them.
 let total=min(collection[0],MAX_PROBES);
 let first_live=min(collection[1],total);
 let live=min(total-first_live,MAX_LIVE_PROBES);
 for(var i=0u;i<live;i++) {
  sum=collection_add(sum,first_live+i,world,direction,rough,filter_sampler);
 }
 return collection_resolve(sum,direction,rough,scale,sky,filter_sampler,rotation,strength);
}

// The variable-sized grid follows the 48-byte header and 256 176-byte probes.
static const uint PROBE_GRID_START=12u+44u*MAX_PROBES;
uint probe_grid_length() {
 uint words;
 __target_switch {
  case metal: words=sgl_sizes[2]/4u;
  default:
   uint stride;
   collection.GetDimensions(words, stride);
 }
 return max(words,PROBE_GRID_START)-PROBE_GRID_START;
}
float4 probe_vector(uint at) {
 return asfloat(uint4(collection[at],collection[at+1],collection[at+2],collection[at+3]));
}
BakedProbe raster_probe(uint index) {
 let at=12u+44u*index;
 return BakedProbe(float4x4(probe_vector(at),probe_vector(at+4),probe_vector(at+8),probe_vector(at+12)),
  probe_vector(at+16),probe_vector(at+20),probe_vector(at+24),probe_vector(at+28),
  probe_vector(at+32),probe_vector(at+36),probe_vector(at+40));
}

// Live probes among them (live_specular_probe.rs).
static const uint MAX_LIVE_PROBES=16u;
