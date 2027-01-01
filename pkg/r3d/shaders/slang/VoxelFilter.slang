// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include "RoundEven.slang"
#include "DynamicGi.slang"
#include "VoxelSurface.slang"

// Crassin et al. 2011, Interactive Indirect Illumination Using Voxel
// Cone Tracing, directional pre-integration. Signed-axis layout after
// Wicked Engine 4323a33 (MIT), WickedEngine/shaders/vxgi_temporalCS.hlsl.
[[vk::binding(0, 0)]] ConstantBuffer<VoxelGiUniform> grid;
[[vk::binding(1, 0)]] StructuredBuffer<VoxelSurface> surfaces;
[[vk::binding(2, 0)]] [format("rgba16f")] WTexture3D<float4> output_mip;
[[vk::binding(3, 0)]] Texture3D<float4> input_mip;
[[vk::binding(7, 0)]] StructuredBuffer<uint2> direct_torus;

static const uint VOXEL_MIP_WIDTH = 4u;
// One thread per voxel cell writes structural opacity for all six faces,
// clearing empty texels and skipping unused emission loads.
[shader("compute")]
[numthreads(VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH)]
void publish(uint3 p : SV_DispatchThreadID) {
 let c=p.y/asuint(grid.eye_n.w);
 let idx=voxel_index(grid,c,uint3(p.x,p.y%asuint(grid.eye_n.w),p.z));
 for(var f=0u;f<VOXEL_FACES;f++){
  let a=float(surfaces[idx].albedo_opacity[f]>>24u)*(1./255.);
  output_mip.Store(uint3(p.x+f*asuint(grid.eye_n.w),p.y,p.z), float4(0.,0.,0.,a));
 }
}
// Publish toroidal direct-lit radiance into logical 3D texture coordinates.
// Empty faces write zero directly, superseding a separate clear pass.
[shader("compute")]
[numthreads(VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH)]
void publish_direct(uint3 p : SV_DispatchThreadID) {
 let c=p.y/asuint(grid.eye_n.w);
 let idx=voxel_index(grid,c,uint3(p.x,p.y%asuint(grid.eye_n.w),p.z));
 let base=idx*VOXEL_FACES;
 for(var f=0u;f<VOXEL_FACES;f++){
  let dst=uint3(p.x+f*asuint(grid.eye_n.w),p.y,p.z);
  if ((surfaces[idx].albedo_opacity[f]>>24u)==0u) {
   output_mip.Store(dst, float4(0.));
   continue;
  }
  let packed=direct_torus[base+f];
  output_mip.Store(dst, float4(unpackHalf2(packed.x),unpackHalf2(packed.y)));
 }
}
[shader("compute")]
[numthreads(VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH)]
void reduce(uint3 p : SV_DispatchThreadID) {
 if (any(p>=textureDimensions(output_mip))) {return;}
 let f=p.x/textureDimensions(output_mip).z;
 let axis=f/2u;
 // The positive face looks toward decreasing coordinates.
 var sum=float4(0.);
 const uint LANES=4u;
 for(var lane=0u;lane<LANES;lane++){
  var q=2u*p;
  q[(axis+1u)%3u]+=lane%2u;
  q[(axis+2u)%3u]+=lane/2u;
  var r=q;
  q[axis]+=1u-f%2u;
  r[axis]+=f%2u;
  // The two children can hold disjoint parts of a tilted opaque
  // surface. Fill the uncovered area with the back child's radiance.
  let front=input_mip[q];
  let back=input_mip[r];
  sum+=front+back*saturate((1.-front.a)/max(back.a,1e-10));
 }
 output_mip.Store(p, sum*.25);
}

// The next mip stores eight exact occupancy bits for its eight mip-3
// macro-cells. Union all signs here so each ray needs just one load.
// Even the smallest base alpha (1/255) survives three /4 reductions.
[shader("compute")]
[numthreads(VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH,VOXEL_MIP_WIDTH)]
void macro_mask(uint3 p : SV_DispatchThreadID) {
 let dims=textureDimensions(output_mip);
 if (any(p>=uint3(dims.z,dims.y,dims.z))) {return;}
 var bits=0u;
 const uint CHILDREN=8u;
 for(var i=0u;i<CHILDREN;i++){
  let child=p*2u+(uint3(i,i>>1u,i>>2u)&uint3(1u));
  for(var f=0u;f<VOXEL_FACES;f++){
   if (input_mip[child+uint3(2u*dims.z*f,0u,0u)].a>0.) {
    bits|=1u<<i;
    break;
   }
  }
 }
 output_mip.Store(p, float4(0.,0.,0.,float(bits)));
}

// The surface torus can scroll relative to every logical atlas texel.
// Rebuild logical indices after structural changes.
// Active face descriptors follow two header words.
struct RelightBrick { uint3 base; uint cascade;};
[[vk::binding(4, 0)]] RWStructuredBuffer<Atomic<uint>> active_faces;
[[vk::binding(5, 0)]] RWStructuredBuffer<Atomic<uint>> args;
[[vk::binding(6, 0)]] StructuredBuffer<uint> counts;
[[vk::binding(8, 0)]] StructuredBuffer<RelightBrick> relight_bricks;
groupshared uint first_group;
// Each occupied brick emits at most 3072 / 64 = 48 descriptors.
// At most 48^3 * 4 * 6 / 64 = 41472 groups on either backend.
[shader("compute")]
[numthreads(GI_FACE_GROUP,1,1)]
void compact(uint3 id : SV_GroupID,uint lane : SV_GroupIndex) {
 let p=id*VOXEL_BRICK;
 let key=brick_index(grid,p.y/asuint(grid.eye_n.w),p%uint3(asuint(grid.eye_n.w)));
 let total=counts[key];
 let count=total&4095u;
 let groups=(count+GI_FACE_GROUP-1u)/GI_FACE_GROUP;
 if (lane==0u && groups!=0u) {
  active_faces[0].add(total>>12u);
  first_group=args[0].add(groups);
  if (first_group==0u) {
   args[1].store(1u);
   args[2].store(1u);
  }
 }
 GroupMemoryBarrierWithGroupSync();
 if (lane>=groups) {return;}
 let index=2u*(first_group+lane);
 let offset=lane*GI_FACE_GROUP;
 let length=min(GI_FACE_GROUP,count-offset);
 active_faces[2u+index].store(pack_face(p));
 active_faces[2u+index+1u].store((face_start(grid,key)+offset)|(length<<24u));
}
// Compact only bricks scheduled for incremental direct relighting.
[shader("compute")]
[numthreads(GI_FACE_GROUP,1,1)]
void compact_relight(uint3 id : SV_GroupID,uint lane : SV_GroupIndex) {
 let brick=relight_bricks[id.x];
 let p=uint3(brick.base.x,brick.base.y+brick.cascade*asuint(grid.eye_n.w),brick.base.z);
 let key=brick_index(grid,brick.cascade,brick.base);
 let total=counts[key];
 let count=total&4095u;
 let groups=(count+GI_FACE_GROUP-1u)/GI_FACE_GROUP;
 if (lane==0u && groups!=0u) {
  first_group=args[0].add(groups);
  if (first_group==0u) {
   args[1].store(1u);
   args[2].store(1u);
  }
 }
 GroupMemoryBarrierWithGroupSync();
 if (lane>=groups) {return;}
 let index=2u*(first_group+lane);
 let offset=lane*GI_FACE_GROUP;
 let length=min(GI_FACE_GROUP,count-offset);
 active_faces[2u+index].store(pack_face(p));
 active_faces[2u+index+1u].store((face_start(grid,key)+offset)|(length<<24u));
}
