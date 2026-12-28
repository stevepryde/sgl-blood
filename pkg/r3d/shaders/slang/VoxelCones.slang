// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "RoundEven.slang"
// Cone quadrature and footprint march adapted from Godot ed1daf0 (MIT),
// servers/rendering/renderer_rd/shaders/environment/{gi,voxel_gi}.glsl.
// Signed slices and L1 normalization after Wicked Engine 4323a33 (MIT),
// WickedEngine/shaders/{voxelConeTracingHF.hlsli,vxgi_temporalCS.hlsl}.
// Crassin et al. 2011, Interactive Indirect Illumination Using Voxel Cone
// Tracing. Premultiplied rgb, opacity in a. No frame phase or light history.

static const uint VOXEL_LAST_MIP = 3u;
float4 voxel_level_dims(Texture3D<float4> atlas,SamplerState linearValue,uint c,float3 uvw,float3 d,uint level,float3 axial,float3 dims) {
 // Clamp at this mip so neighbouring signs and cascades cannot bleed.
 let side=dims.z;
 let inv_dims=1./dims;
 let p=clamp(uvw*side,float3(.5),float3(side-.5))+float3(0.,side*float(c),0.);
 let f=float3(0.,2.,4.)+select(d>float3(0.), float3(1.), float3(0.));
 let w=abs(d);
 let q=clamp(axial*side,float3(.5),float3(side-.5))+float3(0.,side*float(c),0.);
 var a=float4(0.);
 if (w.x>1e-5) { a=atlas.SampleLevel(linearValue, (float3(q.x,p.y,p.z)+float3(side*f.x,0.,0.))*inv_dims, float(level)); }
 var b=float4(0.);
 if (w.y>1e-5) { b=atlas.SampleLevel(linearValue, (float3(p.x,q.y,p.z)+float3(side*f.y,0.,0.))*inv_dims, float(level)); }
 var z=float4(0.);
 if (w.z>1e-5) { z=atlas.SampleLevel(linearValue, (float3(p.xy,q.z)+float3(side*f.z,0.,0.))*inv_dims, float(level)); }
 // A sheet covers its projected footprint even when the other axes
 // are empty. Blend the premultiplied colours over occupied area only.
 let opacity=float3(a.a,b.a,z.a);
 let projected=opacity*saturate(2.*w);
 let alpha=max(projected.x,max(projected.y,projected.z));
 let weight=w/max(w.x,max(w.y,w.z));
 let area=dot(opacity,weight);
 let rgb=(a.rgb*weight.x+b.rgb*weight.y+z.rgb*weight.z)*(alpha/max(area,1e-20));
 return float4(rgb,alpha);
}

// Advance the signed axis by one footprint from the biased origin.
// The next footprint doubles in width. Its near half overlaps this
// one instead of skipping past a one-cell sheet. Lift the transverse
// footprint along the geometric normal, allowing half a cell for the
// receiver, so broad cones cannot reach around the back of a wall.
struct VoxelTap { float4 value; float share;};
VoxelTap voxel_axial(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,uint c,float3 p,float3 d,float travel,float3 geometry,uint level) {
 let grid=g.cascades[c];
 // Sub-cell steps would repeatedly composite the first coarse texel
 // and amplify changes as an object crosses its boundary.
 if (travel<grid.origin_cell.w) { return VoxelTap(float4(0.),voxel_share(g,voxel_radius(g,p),grid.origin_cell.w)); }
 let pitch=grid.origin_cell.w*float(1u<<level);
 let q=p+sign(d)*max(float3(0.),float3(pitch)-abs(d)*travel);
 let centre=p+geometry*max(0.,pitch-.5*grid.origin_cell.w-dot(d,geometry)*travel);
 let share=voxel_share(g,max(voxel_radius(g,centre),voxel_radius(g,q))+select(level==VOXEL_LAST_MIP, 2.*grid.origin_cell.w, 0.),grid.origin_cell.w);
 if (share==0.) { return VoxelTap(float4(0.),0.); }
 let side=grid.origin_cell.w*float(asuint(g.eye_n.w));
 let mip_side=float(asuint(g.eye_n.w)>>level);
 let dims=float3(mip_side*float(VOXEL_FACES),mip_side*float(g.count),mip_side);
 let value=voxel_level_dims(atlas,linearValue,c,(centre-grid.origin_cell.xyz)/side,d,level,(q-grid.origin_cell.xyz)/side,dims);
 return VoxelTap(share*value,share);
}

float voxel_radius(VoxelGiUniform g,float3 p) {
 let v=abs(p-g.eye_n.xyz);
 return max(v.x,max(v.y,v.z));
}
float voxel_share(VoxelGiUniform g,float r,float cell) {
 // Four cells of snap, two of filter support (four at mip 3), then a two-cell fade.
 let end=.5*float(asuint(g.eye_n.w)-VOXEL_BRICK)-2.;
 return 1.-smoothstep(end-2.,end,r/cell);
}
float4 voxel_sample_mip(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 p,float3 d,uint mip,float travel,float3 geometry) {
 // Pick the first grid with room for this footprint. The next grid
 // is only needed across the two-cell coverage transition.
 let end=.5*float(asuint(g.eye_n.w)-VOXEL_BRICK)-2.;
 let r=voxel_radius(g,p);
 let base=g.cascades[0].origin_cell.w;
 let extent=max(r/end,base*float(1u<<min(mip,VOXEL_LAST_MIP+g.count-1u))*.25);
 let c=min(g.count-1u,uint(extent>base)+uint(extent>2.*base)+uint(extent>4.*base));
 if (travel<g.cascades[c].origin_cell.w) { return float4(0.); }
 let level=min(VOXEL_LAST_MIP,max(c,mip)-c);
 let a=voxel_axial(atlas,linearValue,g,c,p,d,travel,geometry,level);
 if (a.share>=.995 || c+1u>=g.count) { return a.value; }
 let b=voxel_axial(atlas,linearValue,g,c+1u,p,d,travel,geometry,max(level,1u)-1u);
 return a.value+(1.-a.share)*b.value;
}

float voxel_pitch(VoxelGiUniform g,float3 p) {
 let r=voxel_radius(g,p);
 var cell=g.cascades[0].origin_cell.w;
 for(var i=1u;i<VOXEL_CASCADES;i++){
  if (i>=g.count) { break; }
  let prev=g.cascades[i-1u].origin_cell.w;
  cell+=prev*(1.-voxel_share(g,r,prev));
 }
 return cell;
}

// Anchor the dyadic sequence to the finest pitch so the chosen mip
// never jumps as a receiver moves through a cascade fade. High reaches
// the widest footprint in seven steps and takes one more at that width.
// Leave unvisited space transparent at the work limit.
static const uint VOXEL_STEPS = 8u;
static const uint VOXEL_CONES = 6u;
float4 voxel_march(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 start,float3 d,float3 geometry) {
 let width=g.cascades[g.count-1u].origin_cell.w*float(1u<<VOXEL_LAST_MIP);
 let max_mip=VOXEL_LAST_MIP+g.count-1u;
 var dist=g.cascades[0].origin_cell.w;
 var value=float4(0.);
 for(var i=0u;i<VOXEL_STEPS;i++){
  if (i>=g.steps || value.a>=.99) { break; }
  let diameter=min(width,dist);
  let p=start+d*dist;
  let tap=voxel_sample_mip(atlas,linearValue,g,p,d,min(i,max_mip),dist,geometry);
  value=voxel_over(value,tap);
  dist+=diameter;
 }
 return value;
}

float3 voxel_start(float3 p,float3 geometry,float cell) {
 // At least one component moves a whole cell even on a space diagonal.
 let m=abs(geometry);
 return p+geometry*(cell/max(max(m.x,m.y),m.z));
}
float3x3 voxel_basis(float3 n) {
 let axis=select(abs(n.y)>.99, float3(1.,0.,0.), float3(0.,1.,0.));
 let t=normalize(cross(axis,n));
 return float3x3(t,cross(n,t),n);
}
static const float3 VOXEL_FOUR[4] = {float3(.707107,0.,.707107),float3(0.,.707107,.707107),
                       float3(-.707107,0.,.707107),float3(0.,-.707107,.707107)};
// Irradiance / pi and occluded fraction, for adding the diffuse sky
// projection on the escaping fraction. The cosine is already in the weights.
float4 voxel_diffuse(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 p,float3 n,float3 geometry) {
 // Orient the ring symmetrically about projected world up. A wall
 // then sees the floor directly below it and on both sides.
 float3 six[6] = {float3(0.,0.,1.),float3(0.,-.866025,.5),float3(.823639,-.267617,.5),
               float3(.509037,.700629,.5),float3(-.509037,.700629,.5),float3(-.823639,-.267617,.5)};
 let basis=voxel_basis(n);
 let cell=voxel_pitch(g,p);
 let start=voxel_start(p,geometry,cell);
 var light=float4(0.);
 for(var i=0u;i<VOXEL_CONES;i++){
  if (i>=g.cones) { break; }
  var dir=six[i];
  // Integer twentieths avoid cumulative roundoff in the unit furnace.
  var weight=select(i==0u, 5., 3.);

  if (g.cones==4u) {
   dir=VOXEL_FOUR[i];
   weight=5.;
  }
  light+=weight*voxel_march(atlas,linearValue,g,start,normalize(mul(dir,basis)),geometry);
 }
 return light/20.;
}

// Amanatides & Woo grid walk. Sample each crossed cell once, without
// axial interpolation. Carry distance into the next coarser grid at
// the exit plane. At most 3*48 cell crossings and one grid exit per
// cascade. Return accumulated visibility on exhaustion.
static const uint SKY_CROSSINGS = VOXEL_CASCADES*(3u*48u+1u);
float4 voxel_sky_ray(Texture3D<float4> atlas,VoxelGiUniform g,float3 receiver,float3 geometry,float3 start,float3 d) {
 let n=int(asuint(g.eye_n.w));
 let step=int3(sign(d));
 let face=int3(0,2,4)+select(d>float3(0.), int3(1), int3(0));
 let inv=1./max(abs(d),float3(1e-20));
 let geom_axis=max(max(abs(geometry.x),abs(geometry.y)),abs(geometry.z));
 var visibility=1.;
 var radiance=float3(0.);
 var origin=start;
 var distance=0.;
 var c=0u;
 var cell=int3(0);
 var q=float3(0.);
 var enter=true;
 var checked_block=int3(-1);
 for(var i=0u;i<SKY_CROSSINGS;i++){
  if (c>=g.count) { break; }
  let grid=g.cascades[c];
  if (enter) {
   let raw=origin+d*distance;
   // Clear at least one cell of the entered cascade along the geometric
   // normal so a grazing ray cannot re-enter a double-sided floor voxel
   // on handover to a coarser cascade.
   let min_lift=grid.origin_cell.w/geom_axis;
   let lift=max(0.,min_lift-dot(raw-receiver,geometry));
   origin=raw+geometry*lift;
   distance=0.;
   q=(origin-grid.origin_cell.xyz)/grid.origin_cell.w;
   cell=int3(select(d<float3(0.), ceil(q)-1., floor(q)));
   enter=false;
   checked_block=int3(-1);
  }
  if (any(cell<int3(0)) || any(cell>=int3(n))) {
   c++;
   enter=true;
   continue;
  }
  // Measure every crossing from the same grid entry. Incremental
  // floating-point additions can reassociate differently across skips.
  let edge=cell+max(step,int3(0));
  let stride=select(step!=int3(0), inv*grid.origin_cell.w, float3(1e30));
  let next=select(step!=int3(0), abs(float3(edge)-q)*stride, float3(1e30));
  let p=cell+int3(0,n*int(c),0);
  let block=p>>uint3(2u);
  if (any(checked_block!=block)) {
   checked_block=block;
   // Each mip-4 byte names eight occupied mip-3 regions. Skip
   // four-cell sub-blocks to preserve the exact DDA crossing order.
   let bits=uint(atlas.Load(int4(block>>uint3(2u), int(VOXEL_LAST_MIP+1u))).a);
   let low=uint3(block>>uint3(1u))&uint3(1u);
   let bit=low.x+2u*low.y+4u*low.z;
   if ((bits&(1u<<bit))==0u) {
    // The exit is at most four crossings away on each moving axis.
    let b=abs(float3(edge+step)-q)*stride;
    let h=abs(float3(edge+2*step)-q)*stride;
    let last=abs(float3(edge+3*step)-q)*stride;
    let lane=cell&int3(3);
    let left=select(step>int3(0), int3(3)-lane, lane);
    let exit=select(left>int3(1), select(left>int3(2), last, h), select(left>int3(0), b, next));
    let travel=select(step!=int3(0), exit, float3(1e30));
    distance=min(travel.x,min(travel.y,travel.z));
    let t=float3(distance);
    let count=int3(next<=t)+int3(b<=t)+int3(h<=t)+int3(last<=t);
    cell+=step*count;
    continue;
   }
  }
  // A single opaque signed face blocks the ray from that side.
  // A zero component is tangent and must not see a parallel floor.
  var opacity=0.;
  var hit_rgb=float3(0.);
  if (step.x!=0) {
   let t=atlas[p+int3(face.x*n,0,0)];
   opacity=t.a;
   hit_rgb=t.rgb;
  }
  if (step.y!=0) {
   let t=atlas[p+int3(face.y*n,0,0)];
   if (t.a>opacity) { opacity=t.a; hit_rgb=t.rgb; }
  }
  if (step.z!=0) {
   let t=atlas[p+int3(face.z*n,0,0)];
   if (t.a>opacity) { opacity=t.a; hit_rgb=t.rgb; }
  }
  radiance+=visibility*hit_rgb;
  visibility*=1.-opacity;
  if (visibility<=0.) { return float4(radiance,0.); }
  distance=min(next.x,min(next.y,next.z));
  let crossed=next<=float3(distance);
  cell+=select(crossed, step, int3(0));
 }
 return float4(radiance,visibility);
}

// Glossy specular sky occlusion and voxel reflection cone. Smoothly
// integrates both lit voxel radiance and sky visibility over the GGX lobe
// aperture (tan half-angle = alpha) with transverse bilinear filtering at
// every mip including level 0 so grazing glossy reflections stay smooth.
// At most SKY_CONE_STEPS taps; unvisited space stays transparent.
static const uint SKY_CONE_STEPS = 40u;
struct VoxelSkyTap { float4 value; float share; bool skip; };
VoxelSkyTap voxel_sky_cone_tap(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,uint c,float3 receiver,float3 p,float3 d,float3 geometry,float cone_alpha,uint level) {
 let grid=g.cascades[c];
 let side=grid.origin_cell.w*float(asuint(g.eye_n.w));
 let inside=all(p>=grid.origin_cell.xyz) && all(p<grid.origin_cell.xyz+float3(side));
 if (!inside) { return VoxelSkyTap(float4(0.),0.,false); }
 var share=1.;
 if (c+1u<g.count) {
  let limit=.5*float(asuint(g.eye_n.w));
  let r=voxel_radius(g,p)/grid.origin_cell.w;
  share=1.-smoothstep(limit-2.,limit,r);
  if (share==0.) { return VoxelSkyTap(float4(0.),0.,false); }
 }
 // Keep the sample's normal-axis coordinate clear of the receiver's own
 // mip cell so grazing glossy cones never self-occlude on an opaque floor,
 // while snapping only the axial coordinate to its texel centre so one-cell
 // shells never dilute along depth and transverse silhouettes filter smoothly.
 let s=float(asuint(g.eye_n.w)>>level);
 let inv_dims=float3(1./(s*float(VOXEL_FACES)),1./(s*float(g.count)),1./s);
 let raw_coord=((p-grid.origin_cell.xyz)/side)*s;
 var coord=raw_coord;
 let n=abs(geometry);
 let g_axis=select(n.x>=max(n.y,n.z), 0u, select(n.y>=n.z, 1u, 2u));
 let r_cell=floor(((receiver[g_axis]-grid.origin_cell.xyz[g_axis])/side)*s);
 if (geometry[g_axis]>0.) {
  coord[g_axis]=max(coord[g_axis],r_cell+1.5);
 } else {
  coord[g_axis]=min(coord[g_axis],r_cell-.5);
 }
 if (level==0u) {
  let cell=clamp(int3(floor(coord)),int3(0),int3(int(asuint(g.eye_n.w))-1));
  let block=(cell+int3(0,int(asuint(g.eye_n.w)*c),0))>>uint3(2u);
  let bits=uint(atlas.Load(int4(block>>uint3(2u), int(VOXEL_LAST_MIP+1u))).a);
  let low=uint3(block>>uint3(1u))&uint3(1u);
  let bit=low.x+2u*low.y+4u*low.z;
  if ((bits&(1u<<bit))==0u) {
   let unlifted=all(int3(floor(raw_coord))==cell);
   return VoxelSkyTap(float4(0.),share,unlifted);
  }
 }
 let ax=clamp(floor(coord)+.5,float3(.5),float3(s-.5))+float3(0.,s*float(c),0.);
 let uvw=clamp(coord,float3(.5),float3(s-.5))+float3(0.,s*float(c),0.);
 let f=float3(0.,2.,4.)+select(d>float3(0.), float3(1.), float3(0.));
 let a=atlas.SampleLevel(linearValue, (float3(ax.x,uvw.y,uvw.z)+float3(s*f.x,0.,0.))*inv_dims, float(level));
 let b=atlas.SampleLevel(linearValue, (float3(uvw.x,ax.y,uvw.z)+float3(s*f.y,0.,0.))*inv_dims, float(level));
 let z=atlas.SampleLevel(linearValue, (float3(uvw.xy,ax.z)+float3(s*f.z,0.,0.))*inv_dims, float(level));
 let mask=smoothstep(float3(0.),float3(.05),abs(d)+float3(cone_alpha));
 let projected=float3(a.a,b.a,z.a)*mask;
 let alpha=saturate(projected.x+projected.y+projected.z);
 let w=abs(d)+float3(1e-5);
 let area=dot(projected,w);
 let rgb=(a.rgb*(mask.x*w.x)+b.rgb*(mask.y*w.y)+z.rgb*(mask.z*w.z))*(alpha/max(area,1e-20));
 return VoxelSkyTap(share*float4(rgb,alpha),share,false);
}
float4 voxel_sky_cone(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 receiver,float3 geometry,float3 start,float3 d,float alpha) {
 let base=g.cascades[0].origin_cell.w;
 let outer=g.cascades[g.count-1u];
 let max_dist=outer.origin_cell.w*float(asuint(g.eye_n.w))*1.732051;
 let limit=.5*float(asuint(g.eye_n.w));
 let aperture=2.*alpha;
 var dist=0.;
 var accum=float4(0.);
 for(var i=0u;i<SKY_CONE_STEPS;i++){
  if (accum.a>=.995 || dist>max_dist) { break; }
  let p=start+d*dist;
  let r=voxel_radius(g,p);
  let c_r=uint(r>=limit*base)+uint(r>=2.*limit*base)+uint(r>=4.*limit*base);
  let c=min(g.count-1u,c_r);
  let min_cell=g.cascades[c].origin_cell.w;
  let max_cell=min_cell*float(1u<<VOXEL_LAST_MIP);
  let diameter=clamp(aperture*dist,min_cell,max_cell);
  let mip=uint(max(0.,round_even(log2(diameter/min_cell))));
  let level=min(VOXEL_LAST_MIP,mip);
  let a=voxel_sky_cone_tap(atlas,linearValue,g,c,receiver,p,d,geometry,alpha,level);
  if (a.skip && a.share>=1.) {
   let grid=g.cascades[c];
   let rel=(p-grid.origin_cell.xyz)/min_cell;
   let b0=floor(rel*.25)*4.;
   let b_edge=select(d>float3(0.), b0+float3(4.), b0);
   let b_t=select(abs(d)>float3(1e-6), (b_edge-rel)*min_cell/d, float3(1e30));
   var skip=min(b_t.x,min(b_t.y,b_t.z))+1e-3*min_cell;
   if (c+1u<g.count) {
    skip=min(skip,max(min_cell,(limit-2.)*min_cell-r));
   }
   dist+=max(min_cell,skip);
   continue;
  }
  var tap=a.value;
  if (a.share<.995 && tap.a<.995 && c+1u<g.count) {
   let b=voxel_sky_cone_tap(atlas,linearValue,g,c+1u,receiver,p,d,geometry,alpha,max(level,1u)-1u);
   tap+=(1.-a.share)*b.value;
  }
  accum=voxel_over(accum,tap);
  dist+=max(.5*min_cell,.5*diameter);
 }
 return float4(accum.rgb,1.-saturate(accum.a));
}

// Mirrors trace an exact mip-0 DDA ray; rougher surfaces trace a
// roughness-matched glossy cone so normal-mapped materials integrate
// sky occlusion and voxel reflection radiance smoothly across edges.
float4 voxel_sky(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 p,float3 geometry,float4 sky) {
 let cell=voxel_pitch(g,p);
 let start=voxel_start(p,geometry,cell);
 if (sky.w<=1e-4) {
  return voxel_sky_ray(atlas,g,p,geometry,start,sky.xyz);
 }
 return voxel_sky_cone(atlas,linearValue,g,p,geometry,start,sky.xyz,sky.w);
}
