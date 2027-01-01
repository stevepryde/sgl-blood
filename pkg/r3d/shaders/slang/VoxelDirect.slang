// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/color_space.slang>
#include "RasterPackedVertex.slang"

#define DEFERRED_GI
#ifdef GI_TRACE
#define INSTANCE_SIZE_INDEX 1
#include "Trace.slang"
#endif
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include "RoundEven.slang"
#include "DynamicGi.slang"
#include "VoxelSurface.slang"
#include "Fog.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "ProbeSampling.slang"
#include "LightRecords.slang"
#include "Clusters.slang"
#include "DecalRecords.slang"
#include "BindLit.slang"
#include "RasterBindLit.slang"

#include "Pbr.slang"
#include "RasterPbr.slang"

#include "Environment.slang"
#include "VolumeShare.slang"
#include "LightGrid.slang"
#include "VoxelCones.slang"
#include "LightReach.slang"
#include "DecalAtlas.slang"
#include "LightCookie.slang"
#include "LookupTables.slang"
#include "RasterLookupTables.slang"

#include "RectLight.slang"
#include "RasterRectLight.slang"

#include "Decals.slang"
#include "VoxelMaterial.slang"
#include "ShadowSampling.slang"

// Structural visibility. Bias the walk one cell along the emitting face's
// geometric normal (and maintain one-cell clearance on coarser handovers) so
// grazing rays never self-shadow on adjacent voxels of the same surface.
// Local segments stop before testing the light's own destination cell so
// ceiling- or wall-mounted lights never self-occlude on their backing surface.
[[vk::binding(1, GI_GROUP)]] StructuredBuffer<VoxelSurface> surfaces;
[[vk::binding(2, GI_GROUP)]] RWStructuredBuffer<uint2> direct_torus;
[[vk::binding(3, GI_GROUP)]] Texture3D<float4> structural;
[[vk::binding(5, GI_GROUP)]] StructuredBuffer<uint> descriptors;

uint3 direct_face_position(uint i) {
 let group=2u*(i/GI_FACE_GROUP);
 let lane=i%GI_FACE_GROUP;
 let span=descriptors[2u+group+1u];
 if (lane>=span>>24u) { return uint3(0xffffffffu); }
 let word=descriptors[2u+group]+active_faces[2u+(span&0xffffffu)+lane];
 return uint3(word&1023u,(word>>10u)&255u,word>>18u);
}
void store_direct(VoxelGiUniform g,uint c,uint3 cell,uint f,float3 rgb,float alpha) {
 let outValue=min(float3(65504.),rgb);
 let idx=voxel_index(g,c,cell)*VOXEL_FACES+f;
 direct_torus[idx]=uint2(packHalf2(outValue.rg),packHalf2(float2(outValue.b,alpha)));
}

// At most three crossings per cell of the largest side, plus handovers.
static const uint VISITS = VOXEL_CASCADES*(3u*48u+1u);
static const uint SKY_RAYS = 4u;
// Reserve full-length walks for sky and every sun, plus sixteen
// diagonal local segments. Shorter segments share the remaining steps.
static const uint DIRECT_VISIBILITY_BUDGET=VISITS*(SKY_RAYS+FRAME_DIRECTIONAL_LIGHTS+16u);
#ifdef GI_TRACE
float structural_visibility(uint cascade,float3 receiver,float3 geometry,float3 d,float limit,bool sun,inout uint budget) {
 if (budget==0u) { return 0.; }
 budget-=1u;
 let cell=frame.dynamic_gi.cascades[cascade].origin_cell.w;
 let sides=select(sun,SCENE_SIDES_DIRECTIONAL_BOTH,SCENE_SIDES_BOTH);
 let segment=SceneRay(float4(receiver+geometry*cell,0.),float4(d,limit));
 return float(scene_trace(segment,SCENE_KINDS_ALL,true,uint2(0u),sides,true).intersection.x==0u);
}
#else
float structural_visibility(uint cascade,float3 receiver,float3 geometry,float3 d,float limit,bool sun,inout uint budget) {
 let g=frame.dynamic_gi;
 let n=int(asuint(g.eye_n.w));
 let use_macro=g.count>3u;
 var c=cascade;
 let step=int3(sign(d));
 let inv=1./max(abs(d),float3(1e-20));
 let origin=receiver+geometry*g.cascades[cascade].origin_cell.w;
 var pos=origin;
 var origin_dist=0.;
 var distance=0.;
 var visible=1.;
 var q=int3(0);
 var at=float3(0.);
 var stride=float3(0.);
 var checked_block=int3(-1);
 var enter=true;
 for(var i=0u;i<VISITS;i++){
  if (budget==0u) { return 0.; }
  budget-=1u;
  let grid=g.cascades[c];
  if (enter) {
   let lift=max(0.,grid.origin_cell.w-dot(pos-receiver,geometry));
   pos+=geometry*lift;
   at=(pos-grid.origin_cell.xyz)/grid.origin_cell.w;
   q=int3(select(d<float3(0.), ceil(at)-1., floor(at)));
   stride=select(step!=int3(0), inv*grid.origin_cell.w, float3(1e30));
   origin_dist=distance;
   checked_block=int3(-1);
   enter=false;
  }
  if (any(q<int3(0)) || any(q>=int3(n))) {
   c++;
   if (c>=g.count) { return visible; }
   pos=origin+d*distance;
   enter=true;
   continue;
  }
  let edge=q+max(step,int3(0));
  let next=select(step!=int3(0), float3(origin_dist)+abs(float3(edge)-at)*stride, float3(1e30));
  let step_end=min(next.x,min(next.y,next.z));
  if (step_end>=limit) { return visible; }
  if (use_macro) {
   let block=(q+int3(0,n*int(c),0))>>uint3(2u);
   if (any(checked_block!=block)) {
    checked_block=block;
    let bits=uint(structural.Load(int4(block>>uint3(2u), int(VOXEL_LAST_MIP+1u))).a);
    let low=uint3(block>>uint3(1u))&uint3(1u);
    let bit=low.x+2u*low.y+4u*low.z;
    if ((bits&(1u<<bit))==0u) {
     let b=float3(origin_dist)+abs(float3(edge+step)-at)*stride;
     let h=float3(origin_dist)+abs(float3(edge+2*step)-at)*stride;
     let last=float3(origin_dist)+abs(float3(edge+3*step)-at)*stride;
     let lane=q&int3(3);
     let left=select(step>int3(0), int3(3)-lane, lane);
     let exit=select(left>int3(1), select(left>int3(2), last, h), select(left>int3(0), b, next));
     let travel=select(step!=int3(0), exit, float3(1e30));
     distance=min(travel.x,min(travel.y,travel.z));
     if (distance>=limit) { return visible; }
     let t=float3(distance);
     let count=int3(next<=t)+int3(b<=t)+int3(h<=t)+int3(last<=t);
     q+=step*count;
     continue;
    }
   }
  }
  let surface=surfaces[voxel_index(g,c,uint3(q))];
  var opacity=0.;
  const uint AXES=3u;
  for(var j=0u;j<AXES;j++){
   if (step[j]==0 || next[j]>=limit) { continue; }
   let face=2u*j;
   var alpha=max(surface.albedo_opacity[face],surface.albedo_opacity[face+1u])>>24u;
   if (sun) { alpha=(surface.caster[face/4u]>>((face%4u)*8u))&255u; }
   opacity=max(opacity,float(alpha)/255.);
  }
  visible*=1.-opacity;
  if (visible<=0.) { return 0.; }
  distance=step_end;
  let cross_axis=next<=float3(distance);
  q+=select(cross_axis, step, int3(0));
 }
 return 0.;
}
#endif
float sky_escape(uint c,float3 p,VoxelMaterial m,inout uint budget) {
 let g=frame.dynamic_gi;
 if (g.count>3u) {
  let cost=g.cones*g.steps;
  budget-=min(budget,cost);
  return 1.-saturate(voxel_diffuse(structural,linear_sampler,g,p,m.normal,m.geometry).a);
 }
 let basis=voxel_basis(m.normal);
 var sum=0.;
 for(var i=0u;i<SKY_RAYS;i++){
  sum+=structural_visibility(c,p,m.geometry,normalize(mul(VOXEL_FOUR[i],basis)),1e30,false,budget);
 }
 return .25*sum;
}
[shader("compute")]
[numthreads(GI_FACE_GROUP,1,1)]
void direct(uint3 lane : SV_DispatchThreadID) {
 let id=direct_face_position(lane.x);
 if (id.x==0xffffffffu) { return; }
 let g=frame.dynamic_gi;
 let f=id.x/asuint(g.eye_n.w);
 let c=id.y/asuint(g.eye_n.w);
 let cell=id%uint3(asuint(g.eye_n.w));
 let grid=g.cascades[c];
 let s=surfaces[voxel_index(g,c,cell)];
 let a=unpack4x8unorm(s.albedo_opacity[f]);
 let emission=voxel_hdr(s.emission[f]);
 let p=grid.origin_cell.xyz+(float3(cell)+.5)*grid.origin_cell.w;
 let lit=(s.caster[1u]&(1u<<(16u+f)))!=0u;
 let material=voxel_material(p,f,grid.origin_cell.w,a.rgb,lit);
 if (!any(material.rho>float3(0.))) {
  store_direct(g,c,cell,f,emission*a.a,a.a);
  return;
 }
 let list=material.list;
 let normal=material.normal;
 let field=grid_sample(p,material.geometry);
 let sky_gate=1.-field.a;
 let sun_gate=smoothstep(0.,.15,1.-field.a);
 var budget=DIRECT_VISIBILITY_BUDGET;
 var light=gi_ambient(normal,1.)*sky_gate;
 if (any(light>float3(0.))) { light*=sky_escape(c,p,material,budget); }
 const float INV_PI=1./3.14159265359;
 if (sun_gate>0.) {
  for(var i=0u;i<FRAME_DIRECTIONAL_LIGHTS;i++){
   let l=frame.directional_lights[i];
   if (l.color_illuminance.w<=0.) { continue; }
   let d=normalize(l.direction_flags.xyz);
   let cosine=dot(d,normal);
   if (cosine<=0. || dot(d,material.geometry)<=0.) {continue;}
   var v=sun_gate;
   if ((asuint(l.direction_flags.w)&DIRECTIONAL_LIGHT_SHADOW)!=0u && l.shadow_opacity>SHADOW_OPACITY_CUTOFF) {
    v*=shadow_opacity_visibility(structural_visibility(c,p,material.geometry,d,1e30,true,budget),l.shadow_opacity);
   }
   light+=l.color_illuminance.xyz*(l.color_illuminance.w*INV_PI*cosine*v);
  }
 }
 for(var i=0u;i<CLUSTER_MOST_ITEMS;i++){
  if (i>=list.lights) {break;}
  let l=lights[cluster_item(list.first+i)];
  if ((l.flags&LIGHT_EMITS_INTO_GI)==0u) { continue; }
  let reach=light_reach(l,p,normal,normal,false,0.);
  if (reach.attenuation<=0.) {continue;}
  let delta=l.position-p;
  var factor=max(0.,dot(normal,reach.direction))*INV_PI;
  if (reach.rect) {
   let form=rect_light_form(delta,l.half_width,light_rect_half_height(l));
   factor=ltc_horizon_clip(form,dot(normal,form));
  }
  if (factor<=0. || (!reach.rect && dot(delta,material.geometry)<=0.)) { continue; }
  if ((l.flags&LIGHT_CASTS_SHADOW)!=0u && l.shadow_opacity>SHADOW_OPACITY_CUTOFF) {
   let start=p+material.geometry*grid.origin_cell.w;
   let clearance=max(0.,grid.origin_cell.w-dot(delta,material.geometry));
   let to_light=(l.position+material.geometry*clearance)-start;
   let seg_len=length(to_light);
   if (seg_len>1e-5) {
    factor*=shadow_opacity_visibility(structural_visibility(c,p,material.geometry,to_light/seg_len,seg_len,false,budget),l.shadow_opacity);
   }
  }
  light+=factor*l.color*reach.attenuation*light_cookie(l,p,material.dx,material.dy);
 }
 let result=emission+light*material.rho;
 store_direct(g,c,cell,f,result*a.a,a.a);
}
