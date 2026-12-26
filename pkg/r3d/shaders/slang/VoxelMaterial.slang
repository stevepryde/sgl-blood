// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#ifdef GI_TRACE
#define GI_GROUP 3
#else
#define GI_GROUP 1
#endif
// Both lighting passes evaluate the same decal-modified diffuse reflectance.
// Keep the structural surface intact so decals never invalidate geometry.
struct VoxelMaterial {
 float3 geometry;
 float3 normal;
 float3 rho;
 float3 dx;
 float3 dy;
 ClusterRange list;
};
VoxelMaterial voxel_material(float3 p,uint f,float cell,float3 albedo,bool lit) {
 let axis=f/2u;
 var n=float3(0.);
 n[axis]=select(f%2u!=0u, -1., 1.);
 var dx=float3(0.);
 dx[(axis+1u)%3u]=cell;
 let dy=cross(n,dx);
 let list=cluster_volume_range(p);
 if (!lit) { return VoxelMaterial(n,n,float3(0.),dx,dy,list); }
 let m=decal_surface(DecalSurface(albedo,n,1.,0.),list,p,n,dx,dy);
 return VoxelMaterial(n,m.normal,saturate(m.base*(1.-m.metallic)),dx,dy,list);
}

// Active face descriptors follow two header words.
[[vk::binding(4, GI_GROUP)]] StructuredBuffer<uint> active_faces;
// Descriptors point at brick-local lists. The final group of a brick
// can be short. A sentinel rejects its inactive lanes before any loads
// from the field. Packed components cannot carry (max x=287, y=191).
uint3 face_position(uint i) {
 let group=2u*(i/GI_FACE_GROUP);
 let lane=i%GI_FACE_GROUP;
 let span=active_faces[2u+group+1u];
 if (lane>=span>>24u) { return uint3(0xffffffffu); }
 let word=active_faces[2u+group]+active_faces[2u+(span&0xffffffu)+lane];
 return uint3(word&1023u,(word>>10u)&255u,word>>18u);
}
