// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include "RoundEven.slang"
#include "DynamicGi.slang"
#include "VoxelSurface.slang"
#include "VoxelCommon.slang"
#include "RayCommon.slang"

// Schwarz & Seidel 2010, Fast Parallel Surface and Solid Voxelization
// on GPUs, section 3: triangle-parallel plane and projected edge tests
// with a large-triangle 8x8 tile split. Compute tiles replace
// rasterization and require no optional GPU features.
[[vk::constant_id(207)]] const bool ray_textures_enabled = false;

void add_term(uint i,uint x) {
 let old=sums[i].add(x);
 if (old>0xffffffffu-x) { sums[i+1u].add(1u); }
}
void add_term64(uint i,float x) {
 let hi=floor(x/4294967296.);
 let lo=uint(x-hi*4294967296.);
 if (lo!=0u) { add_term(i,lo); }
 if (hi>0.) { sums[i+1u].add(uint(hi)); }
}
struct VoxelPaint {
 float3 albedo; float3 emission; bool both; bool caster; bool lit;
};
void accumulate(uint i,VoxelPaint t,float coverage,float2 bounds) {
 // At a shared plane both cells cast shadows. Deposit projected area
 // once per signed face, in the cell behind the face. The cell in
 // front sees only contact at its near boundary.
 let emits=any(t.emission>float3(0.));
 let w=select(bounds.y<=-.5,1.,coverage);
 add_term(i,uint(w));
 if (t.lit && (sums[i+3u].load()&0x80000000u)==0u) {
  sums[i+3u].or(0x80000000u);
 }
 let a=uint3(round_even(saturate(t.albedo)*w*255.));
 if (a.x!=0u) { add_term(i+4u,a.x); }
 if (a.y!=0u) { add_term(i+6u,a.y); }
 if (a.z!=0u) { add_term(i+8u,a.z); }
 if (emits) {
  let e=round_even(clamp(t.emission,float3(0.),float3(65408.))*w*256.);
  if (e.x>0.) { add_term64(i+10u,e.x); }
  if (e.y>0.) { add_term64(i+12u,e.y); }
  if (e.z>0.) { add_term64(i+14u,e.z); }
  add_term(i+16u,uint(w));
  let depth=asuint(saturate(.5+bounds.y));
  if (depth>sums[i+18u].load()) { sums[i+18u].max(depth); }
 }else{
  let depth=asuint(saturate(.5-bounds.x));
  if (depth>sums[i+19u].load()) { sums[i+19u].max(depth); }
 }
}
void route(uint base,uint axis,VoxelPaint t,float n,Clipped clip) {
 let area=clip.area[axis];
 if (n==0.) { return; }
 let i=base+2u*axis*VOXEL_SUM_WORDS;
 let w=max(1.,round_even(saturate(area)*AREA_UNITS));
 if (t.caster) {
  add_term(i+2u,uint(w));
  add_term(i+VOXEL_SUM_WORDS+2u,uint(w));
 }
 // An edge contact contributes the minimum coverage quantum but no
 // projected area. Its fallback centroid cannot bound a surface depth.
 let bounds=select(area>0., float2(clip.lo[axis],clip.hi[axis]), float2(.5,-.5));
 if (t.both || n>0.) { accumulate(i,t,w,bounds); }
 if (t.both || n<0.) { accumulate(i+VOXEL_SUM_WORDS,t,w,-bounds.yx); }
}

// The UV area per square cell in the transformed triangle. Applying
// the binding transform before differencing includes its scale and UV set.
float4 voxel_map(SceneMaterial m,uint slot,uint image,float2 uv[3],float2 uv1[3],float3 b,float twice_area,bool srgb) {
 if (!ray_textures_enabled || image==0u) { return float4(1.); }
 let a=scene_map_uv(m,slot,uv[0],uv1[0]);
 let u=scene_map_uv(m,slot,uv[1],uv1[1])-a;
 let v=scene_map_uv(m,slot,uv[2],uv1[2])-a;
 let footprint=abs(u.x*v.y-u.y*v.x)/twice_area;
 return scene_sample_map(m.values.map_samplers,image,slot,a+u*b.y+v*b.z,srgb,footprint);
}
float3 voxel_position(SectionRef s,uint vertex) {
 var position=scene_shown_position(s.object,s.mesh,vertex);
 if (s.displaced!=0u) {
  position=scene_vertex_position(s.displaced+vertex*PACKED_VERTEX_WORDS);
 }
 return (mul(float4(position,1.),objects[s.object].model)).xyz;
}
void voxel_triangle(SectionRef sref,uint3 tri,float4 origin_cell,uint3 base,out float3 a,out float3 b,out float3 c) {
 a=(voxel_position(sref,tri.x)-origin_cell.xyz)/origin_cell.w-float3(base);
 b=(voxel_position(sref,tri.y)-origin_cell.xyz)/origin_cell.w-float3(base);
 c=(voxel_position(sref,tri.z)-origin_cell.xyz)/origin_cell.w-float3(base);
 // A sheet on a cell plane covers both neighbours. Transform and reciprocal
 // roundoff can tilt a coplanar axis by a few ULPs and leave one neighbour
 // empty. Flatten only axes constant within roundoff relative to lateral span.
 let lo=min(a,min(b,c));
 let hi=max(a,max(b,c));
 let span=hi-lo;
 let lateral=max(span.x,max(span.y,span.z));
 if (lateral<=0.) { return; }
 let scale=max(abs(a),max(abs(b),abs(c)))+float3(float(asuint(grid.eye_n.w)));
 let tol=VOXEL_EPS*scale;
 let flat=span<=min(float3(.25*lateral),tol);
 let mid=.5*(lo+hi);
 let plane=round_even(mid);
 let sheet=select(abs(mid-plane)<=tol,plane,mid);
 a=select(flat,sheet,a);
 b=select(flat,sheet,b);
 c=select(flat,sheet,c);
}
// For each edge test the three separating axes edge x coordinate axis.
bool separated(float3 p,float3 q,float3 other) {
 let e=q-p;
 let scale=max(abs(p),max(abs(q),abs(other)));
 let r=.5*(abs(e.yzx)+abs(e.zxy))+VOXEL_EPS*(abs(e.yzx)*scale.zxy+abs(e.zxy)*scale.yzx);
 let a=cross(e,p);
 let b=cross(e,other);
 return any(min(a,b)>r) || any(max(a,b)<-r);
}
// Convex clipping adds at most one vertex per plane to the triangle.
// Two alternating arrays, six planes, at most 6*9+9 visits per cell.
// Contact with no area still conservatively occupies one quantum.
static const uint CLIP_PLANES = 6u;
static const uint CLIP_VERTICES = 9u;
struct Clipped { float3 area; float3 pointValue; float3 lo; float3 hi;};
Clipped clipped_area(float3 a,float3 b,float3 c) {
 float3 poly[2][CLIP_VERTICES] = {};
 poly[0][0]=a;
 poly[0][1]=b;
 poly[0][2]=c;
 var count=3u;
 for(var k=0u;k<CLIP_PLANES;k++){
  let src=k%2u;
  let dst=1u-src;
  let axis=k/2u;
  let side=select(src==1u, -1., 1.);
  var prev=poly[src][count-1u];
  var h=.5-side*prev[axis];
  var size=0u;
  for(var j=0u;j<CLIP_VERTICES;j++){
   if (j>=count) { break; }
   let v=poly[src][j];
   let next=.5-side*v[axis];
   if (h*next<0.) {
    poly[dst][size]=lerp(prev,v,h/(h-next));
    size++;
   }
   if (next>=0.) {
    poly[dst][size]=v;
    size++;
   }
   prev=v;
   h=next;
  }
  if (size<3u || size>CLIP_VERTICES) { return Clipped(); }
  count=size;
 }
 var area=float3(0.);
 var pointValue=poly[0][0]+poly[0][1];
 var lo=min(poly[0][0],poly[0][1]);
 var hi=max(poly[0][0],poly[0][1]);
 for(var j=2u;j<CLIP_VERTICES;j++){
  if (j>=count) { break; }
  pointValue+=poly[0][j];
  lo=min(lo,poly[0][j]);
  hi=max(hi,poly[0][j]);
  area+=cross(poly[0][j-1u]-poly[0][0],poly[0][j]-poly[0][0]);
 }
 return Clipped(.5*abs(area),pointValue/float(count),lo,hi);
}

struct TriInfo {
 bool loaded;
 SceneMaterial material;
 uint3 vertices;
 float2 uv[3];
 float2 uv1[3];
 float size;
 float4 tint;
 float3 override_emission;
 bool unlit;
 bool emits;
 bool both;
 bool caster;
};
TriInfo load_tri_info(uint obj,uint mesh,uint3 tri,float3 n) {
 let material=scene_material(scene_source[mesh+SCENE_MESH_MATERIAL_WORD]);
 let values=material.values;
 let vertices=uint3(scene_vertex_word(mesh,tri.x),scene_vertex_word(mesh,tri.y),scene_vertex_word(mesh,tri.z));
 let rect=scene_mesh_uv_rect(mesh);
 float2 uv[3]={scene_vertex_uv(vertices.x,rect),scene_vertex_uv(vertices.y,rect),scene_vertex_uv(vertices.z,rect)};
 float2 uv1[3]={scene_vertex_uv1(mesh,tri.x),scene_vertex_uv1(mesh,tri.y),scene_vertex_uv1(mesh,tri.z)};
 return TriInfo(
  true,
  material,
  vertices,
  uv,
  uv1,
  length(n),
  object_override_tint(obj),
  object_override_emission(obj),
  (values.flags&MATERIAL_UNLIT)!=0u,
  ray_emits_into_gi(values.flags,objects[obj].flags),
  (values.flags&MATERIAL_DOUBLE_SIDED)!=0u,
  (material.flags&MATERIAL_BINDING_NO_DIRECTIONAL_SHADOW)==0u,
 );
}
void voxelize_cell(
 uint brick_idx,
 uint3 q,
 float3 a,
 float3 b,
 float3 c,
 float3 lo,
 float3 hi,
 float3 n,
 float3 m,
 float3 n_err,
 float3 normal,
 float plane_half,
 uint z,
 uint obj,
 uint mesh,
 uint3 tri,
 inout TriInfo info) {
 let corner=float3(q);
 if (any(corner>hi) || any(corner+1.<lo)) { return; }
 let p=corner+.5;
 let u=a-p;
 let v=b-p;
 let w=c-p;
 let du=abs(dot(n,u));
 let dv=abs(dot(n,v));
 let dw=abs(dot(n,w));
 let min_dist=min(du,min(dv,dw));
 let nearest=select(du<=min(dv,dw), u, select(dv<=dw, v, w));
 let plane_err=dot(n_err,abs(nearest)+float3(.5))+VOXEL_EPS*dot(m,abs(nearest));
 if (min_dist>plane_half+plane_err) { return; }
 if (separated(u,v,w) || separated(v,w,u) || separated(w,u,v)) { return; }
 if (!info.loaded) {
  info=load_tri_info(obj,mesh,tri,n);
 }
 let clip=clipped_area(u,v,w);
 // Project the clipped polygon's interior point onto the dominant
 // plane. Clamp zero-area contact samples back to the triangle.
 let delta=clip.pointValue-u;
 let bary=float2(cross(delta,c-a)[z],cross(b-a,delta)[z])/n[z];
 let weights=max(float3(1.-bary.x-bary.y,bary),float3(0.));
 let blend=weights/dot(weights,float3(1.));
 let material=info.material;
 let values=material.values;
 let base_map=voxel_map(material,MATERIAL_SLOT_BASE,material.textures[SCENE_TEXTURE_BASE],info.uv,info.uv1,blend,info.size,true);
 let color=values.base*scene_interpolated_color(info.vertices,blend)*base_map*info.tint;
 if (material_cut_out(values,color.a)) { return; }
 let mr=voxel_map(material,MATERIAL_SLOT_METALLIC_ROUGHNESS,material.textures[SCENE_TEXTURE_METALLIC_ROUGHNESS],info.uv,info.uv1,blend,info.size,false);
 var emission=float3(0.);
 if (info.emits) {
  let texel=voxel_map(material,MATERIAL_SLOT_EMISSION,material.textures[SCENE_TEXTURE_EMISSION],info.uv,info.uv1,blend,info.size,true);
  emission=ray_mapped_emission(material,texel.rgb)+info.override_emission;
  if (info.unlit) { emission+=color.rgb; }
 }
 let albedo=select(info.unlit, float3(0.), color.rgb*(1.-values.metallic*mr.b));
 let t=VoxelPaint(albedo,emission,info.both,info.caster,!info.unlit);
 let base=scratch_base(brick_idx,q);
 route(base,0u,t,normal.x,clip);
 route(base,1u,t,normal.y,clip);
 route(base,2u,t,normal.z,clip);
}

// One thread per triangle in a 64-triangle section chunk. Small triangles
// (<=16 columns in the dominant plane) voxelize inline; larger triangles
// append to `large_jobs` for 8x8 workgroup parallelization, falling back
// inline if the fixed buffer is full.
static const uint COLUMN_CELLS = VOXEL_BRICK;
static const uint SMALL_TRI_COLS = 16u;
static const uint MAX_BRICK_COLS = VOXEL_BRICK*VOXEL_BRICK;
[shader("compute")]
[numthreads(VOXEL_TRI_GROUP,1,1)]
void voxelize(uint3 id : SV_GroupID,uint3 lane : SV_GroupThreadID) {
 let index=id.x+id.y*VOXEL_ROWS;
 if (index>=jobs[0].load()) { return; }
 let job=uint2(jobs[2u+2u*index].load(),jobs[3u+2u*index].load());
 let sref_idx=job.x;
 let brick_idx=job.y&255u;
 let tri_idx=(job.y>>8u)+lane.x;
 let sref=section_at(sref_idx);
 let section=scene_source[sref.mesh+SCENE_MESH_SECTIONS]+sref.section*SCENE_SECTION_WORDS;
 if (tri_idx>=(scene_source[section+SCENE_SECTION_TRIANGLES]&~SCENE_SECTION_PAIRED)) { return; }
 let first=scene_source[sref.mesh+SCENE_MESH_INDICES]+scene_source[section+SCENE_SECTION_FIRST_INDEX];
 let tri=scene_triangle_at(first+3u*tri_idx);
 let brick=bricks[brick_idx];
 let g=grid.cascades[brick.cascade];
 float3 a,b,c;
 voxel_triangle(sref,tri,g.origin_cell,brick.base,a,b,c);
 let scale=max(abs(a),max(abs(b),abs(c)))+float3(float(asuint(grid.eye_n.w)));
 let lo=min(a,min(b,c))-VOXEL_EPS*scale;
 let hi=max(a,max(b,c))+VOXEL_EPS*scale;
 if (any(hi<float3(0.)) || any(lo>float3(float(VOXEL_BRICK)))) { return; }
 let e1=b-a;
 let e2=c-a;
 let n=cross(e1,e2);
 let m=abs(n);
 let z=select(m.z>max(m.x,m.y), 2u, select(m.y>m.x, 1u, 0u));
 if (m[z]==0.) { return; }
 let x=(z+1u)%3u;
 let y=(z+2u)%3u;
 let max_cell=float(VOXEL_BRICK-1u);
 let min_x_f=max(0.,ceil(lo[x]-1.));
 let max_x_f=min(max_cell,floor(hi[x]));
 let min_y_f=max(0.,ceil(lo[y]-1.));
 let max_y_f=min(max_cell,floor(hi[y]));
 let first_cell=max(0.,floor(lo[z]));
 let last_cell=min(max_cell,floor(hi[z]));
 if (min_x_f>max_x_f || min_y_f>max_y_f || first_cell>last_cell) { return; }
 let min_x=uint(min_x_f);
 let max_x=uint(max_x_f);
 let min_y=uint(min_y_f);
 let max_y=uint(max_y_f);
 let nx=max_x-min_x+1u;
 let cols=nx*(max_y-min_y+1u);
 if (cols>SMALL_TRI_COLS) {
  let slot=large_jobs[0].add(1u);
  if (slot<LARGE_JOB_CAPACITY) {
   large_jobs[2u+2u*slot].store(sref_idx);
   large_jobs[3u+2u*slot].store(brick_idx|(tri_idx<<8u));
   return;
  }
 }
 // Small triangles and queue overflow share the same bounded column walk.
 let n_err=VOXEL_EPS*(abs(e1.yzx)*abs(e2.zxy)+abs(e1.zxy)*abs(e2.yzx));
 let obj=sref.object;
 let mesh=sref.mesh;
 let normal=select((objects[obj].flags&OBJECT_MIRRORED)!=0u, -n, n);
 let plane_half=.5*(m.x+m.y+m.z);
 var info=TriInfo();
 for(var col=0u;col<MAX_BRICK_COLS;col++){
  if (col>=cols) { break; }
  var q=uint3(0u);
  q[x]=min_x+col%nx;
  q[y]=min_y+col/nx;
  for(var k=0u;k<COLUMN_CELLS;k++){
   let h=first_cell+float(k);
   if (h>last_cell) { break; }
   q[z]=uint(h);
   voxelize_cell(brick_idx,q,a,b,c,lo,hi,n,m,n_err,normal,plane_half,z,obj,mesh,tri,info);
  }
 }
}

// One 8x8 workgroup per large triangle/brick pair. Lane (0,0) transforms
// the triangle once into workgroup shared memory; each lane owns one
// dominant-plane column inside the triangle's clamped 2D footprint.
groupshared float3 wg_a;
groupshared float3 wg_b;
groupshared float3 wg_c;
groupshared float3 wg_lo;
groupshared float3 wg_hi;
groupshared float3 wg_n;
groupshared float3 wg_m;
groupshared float3 wg_n_err;
groupshared float3 wg_normal;
groupshared uint3 wg_tri;
groupshared uint wg_obj;
groupshared uint wg_mesh;
groupshared uint wg_brick;
groupshared uint wg_z;
groupshared uint wg_min_x;
groupshared uint wg_max_x;
groupshared uint wg_min_y;
groupshared uint wg_max_y;
groupshared float wg_first_cell;
groupshared float wg_last_cell;
groupshared float wg_plane_half;
groupshared uint wg_skip;
[shader("compute")]
[numthreads(VOXEL_BRICK,VOXEL_BRICK,1)]
void voxelize_large(uint3 id : SV_GroupID,uint3 lane : SV_GroupThreadID) {
 let index=id.x+id.y*VOXEL_ROWS;
 if (lane.x==0u && lane.y==0u) {
  let limit=min(large_jobs[0].load(),LARGE_JOB_CAPACITY);
  if (index>=limit) {
   wg_skip=1u;
  } else {
   let job=uint2(large_jobs[2u+2u*index].load(),large_jobs[3u+2u*index].load());
   let sref=section_at(job.x);
   let brick_idx=job.y&255u;
   let tri_idx=job.y>>8u;
   let section=scene_source[sref.mesh+SCENE_MESH_SECTIONS]+sref.section*SCENE_SECTION_WORDS;
   let first=scene_source[sref.mesh+SCENE_MESH_INDICES]+scene_source[section+SCENE_SECTION_FIRST_INDEX];
   let tri=scene_triangle_at(first+3u*tri_idx);
   let brick=bricks[brick_idx];
   let g=grid.cascades[brick.cascade];
   float3 a,b,c;
   voxel_triangle(sref,tri,g.origin_cell,brick.base,a,b,c);
   let scale=max(abs(a),max(abs(b),abs(c)))+float3(float(asuint(grid.eye_n.w)));
   let lo=min(a,min(b,c))-VOXEL_EPS*scale;
   let hi=max(a,max(b,c))+VOXEL_EPS*scale;
   let e1=b-a;
   let e2=c-a;
   let n=cross(e1,e2);
   let m=abs(n);
   let z=select(m.z>max(m.x,m.y), 2u, select(m.y>m.x, 1u, 0u));
   let x=(z+1u)%3u;
   let y=(z+2u)%3u;
   let max_cell=float(VOXEL_BRICK-1u);
   let min_x_f=max(0.,ceil(lo[x]-1.));
   let max_x_f=min(max_cell,floor(hi[x]));
   let min_y_f=max(0.,ceil(lo[y]-1.));
   let max_y_f=min(max_cell,floor(hi[y]));
   let first_cell=max(0.,floor(lo[z]));
   let last_cell=min(max_cell,floor(hi[z]));
   wg_skip=select(m[z]==0. || min_x_f>max_x_f || min_y_f>max_y_f || first_cell>last_cell, 1u, 0u);
   wg_a=a;
   wg_b=b;
   wg_c=c;
   wg_lo=lo;
   wg_hi=hi;
   wg_n=n;
   wg_m=m;
   wg_n_err=VOXEL_EPS*(abs(e1.yzx)*abs(e2.zxy)+abs(e1.zxy)*abs(e2.yzx));
   wg_normal=select((objects[sref.object].flags&OBJECT_MIRRORED)!=0u, -n, n);
   wg_tri=tri;
   wg_obj=sref.object;
   wg_mesh=sref.mesh;
   wg_brick=brick_idx;
   wg_z=z;
   wg_min_x=uint(min_x_f);
   wg_max_x=uint(max_x_f);
   wg_min_y=uint(min_y_f);
   wg_max_y=uint(max_y_f);
   wg_first_cell=first_cell;
   wg_last_cell=last_cell;
   wg_plane_half=.5*(m.x+m.y+m.z);
  }
 }
 GroupMemoryBarrierWithGroupSync();
 if (wg_skip!=0u || lane.x<wg_min_x || lane.x>wg_max_x || lane.y<wg_min_y || lane.y>wg_max_y) {
  return;
 }
 let z=wg_z;
 let x=(z+1u)%3u;
 let y=(z+2u)%3u;
 var q=uint3(0u);
 q[x]=lane.x;
 q[y]=lane.y;
 var info=TriInfo();
 for(var k=0u;k<COLUMN_CELLS;k++){
  let h=wg_first_cell+float(k);
  if (h>wg_last_cell) { break; }
  q[z]=uint(h);
  voxelize_cell(wg_brick,q,wg_a,wg_b,wg_c,wg_lo,wg_hi,wg_n,wg_m,wg_n_err,wg_normal,wg_plane_half,z,wg_obj,wg_mesh,wg_tri,info);
 }
}
