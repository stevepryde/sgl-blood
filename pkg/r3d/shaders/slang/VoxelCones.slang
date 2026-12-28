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
float4 voxel_level(Texture3D<float4> atlas,SamplerState linearValue,uint c,float3 centre,float3 d,uint level,float3 axial,float3 dims) {
 // Clamp at this mip so neighbouring signs and cascades cannot bleed.
 let side=dims.z;
 let inv_dims=1./dims;
 let p=clamp(centre,float3(.5),float3(side-.5))+float3(0.,side*float(c),0.);
 let f=float3(0.,2.,4.)+select(d>float3(0.), float3(1.), float3(0.));
 // Mask tangent projections without branching around the filter reads.
 let w=select(abs(d)>float3(1e-5),abs(d),float3(0.));
 let q=clamp(axial,float3(.5),float3(side-.5))+float3(0.,side*float(c),0.);
 let a=atlas.SampleLevel(linearValue, (float3(q.x,p.y,p.z)+float3(side*f.x,0.,0.))*inv_dims, float(level));
 let b=atlas.SampleLevel(linearValue, (float3(p.x,q.y,p.z)+float3(side*f.y,0.,0.))*inv_dims, float(level));
 let z=atlas.SampleLevel(linearValue, (float3(p.xy,q.z)+float3(side*f.z,0.,0.))*inv_dims, float(level));
 // A sheet covers its projected footprint even when the other axes
 // are empty. Blend the premultiplied colours over occupied area only.
 let opacity=float3(a.a,b.a,z.a);
 // A dominant component is at least 1/sqrt(3). Give it full
 // coverage, tapering the other projections smoothly to zero at
 // tangency. A face almost parallel to the ray must not dominate
 // the radiance of a narrow emitter.
 let projected=opacity*smoothstep(float3(0.),float3(.57735027),w);
 let alpha=max(projected.x,max(projected.y,projected.z));
 let area=dot(opacity,w);
 let rgb=(a.rgb*w.x+b.rgb*w.y+z.rgb*w.z)*(alpha/max(area,1e-20));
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
 let mip_side=float(asuint(g.eye_n.w)>>level);
 let dims=float3(mip_side*float(VOXEL_FACES),mip_side*float(g.count),mip_side);
 let value=voxel_level(atlas,linearValue,c,(centre-grid.origin_cell.xyz)/pitch,d,level,(q-grid.origin_cell.xyz)/pitch,dims);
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
float4 voxel_sample_mip(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 p,float3 d,uint mip,float diameter,float travel,float3 geometry) {
 // Pick the first grid with room for this footprint. The next grid
 // is only needed across the two-cell coverage transition.
 let end=.5*float(asuint(g.eye_n.w)-VOXEL_BRICK)-2.;
 let r=voxel_radius(g,p);
 let base=g.cascades[0].origin_cell.w;
 let extent=max(r/end,diameter*.25);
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
  let tap=voxel_sample_mip(atlas,linearValue,g,p,d,min(i,max_mip),diameter,dist,geometry);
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

// Walk the glossy cone in slices perpendicular to the dominant ray axis.
// Each slice is a plane through texel centres. Intersect the *ray* with
// that plane before filtering the two transverse coordinates. Snapping
// the lookup without moving along the ray shifts the silhouette whenever
// a neighbouring pixel starts its march at a different sub-cell phase.

uint voxel_major_axis(float3 v) {
 return select(v.x>=max(v.y,v.z),0u,select(v.y>=v.z,1u,2u));
}
struct SkyCone {
 uint axis;
 uint normal_axis;
 float3 slope;
 float3 faces;
 float3 projection;
 float3 alignment;
 float3 span;
 float3 drift;
 float growth;
};
// A side texel stores coverage integrated through its thickness.
// Reconstruct the footprint swept between slab centres, allowing
// half a cell of support on either side. At a boundary the two
// choices of centre give the same pair of full weights.
float voxel_sky_side(Texture3D<float4> atlas,SamplerState linearValue,SkyCone cone,uint axis,uint level,float3 q,float3 entry,float3 uvw,float3 scale,float n,float outward,float first,float focus) {
 if (cone.axis==axis) { return 0.; }
 let centre=floor(q[axis])+.5;
 let offset=q[axis]-centre;
 let dir=select(offset>=0.,1.,-1.);
 let r=cone.slope[axis];
 // A resolved layer is sampled where the ray crosses its plane.
 // For a grazing or broad cone, move to the slab entrance while
 // growing the contribution of the two neighbouring layers.
 let k=cone.normal_axis;
 let base=uvw+float3(cone.faces[axis],0.,0.);
 let sharp=cone.alignment[axis]*focus;
 let step=cone.slope*(sign(r)/max(abs(r),.25));
 let projected=q-offset*step;
 let span=cone.span[axis];
 let d=2.*abs(offset);
 let adjacent=centre+dir;
 let valid=adjacent>0. && adjacent<n && (axis!=k || outward*adjacent>=first);
 let w=select(valid,min(1.,span+d),0.);
 // At the entrance both layers share their other coordinates, so
 // one linear read recovers both projected areas.
 let folded=select(sharp>0.,0.,w);
 let pair=1.+folded;
 var at=lerp(entry,projected,sharp);
 at[axis]=centre+dir*folded/pair;
 at[k]=outward*max(outward*at[k],first);
 var a=atlas.SampleLevel(linearValue,base+(clamp(at,float3(.5),float3(n-.5))-entry)*scale,float(level)).a*pair;
 if (valid && sharp>0. && sharp<1.) {
  // The two planes have different intersections. At the cell
  // centre both neighbours use the entrance. At the boundary the
  // layers exchange roles with identical positions and weights.
  let reach=smoothstep(sharp,1.,d);
  at=lerp(entry,projected+dir*step,sharp*reach);
  at[axis]=adjacent;
  at[k]=outward*max(outward*at[k],first);
  let b=atlas.SampleLevel(linearValue,base+(clamp(at,float3(.5),float3(n-.5))-entry)*scale,float(level)).a;
  a=lerp(a+w*b,max(a,reach*b),sharp);
 }
 let other=centre-dir;
 if (span>d && sharp<1. && other>0. && other<n && (axis!=k || outward*other>=first)) {
  var pos=base;
  pos[axis]+=(other-entry[axis])*scale[axis];
  a+=atlas.SampleLevel(linearValue,pos,float(level)).a*(span-d)*(1.-sharp);
 }
 // A tilted surface contributes to more than one projection.
 // At grazing incidence the projected areas overlap. Fade partial
 // side coverage until the ray drifts one cone diameter or the
 // cell is solid.
 return saturate(a)*cone.projection[axis]*smoothstep(0.,1.,a+cone.drift[axis]);
}

float3 voxel_sky_cone_tap(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,uint c,float3 receiver,float3 p,float3 geometry,SkyCone cone,uint level) {
 let grid=g.cascades[c];
 let cell=grid.origin_cell.w;
 let pitch=cell*float(1u<<level);
 let side=cell*float(asuint(g.eye_n.w));
 let local=p-grid.origin_cell.xyz;
 if (any(local<float3(0.)) || any(local>=float3(side))) { return float3(0.); }
 var coord=local/pitch;
 let depth=coord[cone.axis];
 coord+=cone.slope*sign(cone.slope[cone.axis])*(floor(depth)+.5-depth);
 var share=1.;
 if (c+1u<g.count) {
  // The grid snaps by whole bricks. Fade before either the nominal
  // range or the actual edge, whichever the ray reaches first.
  let limit=.5*float(asuint(g.eye_n.w));
  let here=coord*pitch;
  let edge=abs(here-.5*side);
  let r=max(voxel_radius(g,grid.origin_cell.xyz+here),max(edge.x,max(edge.y,edge.z)))/cell;
  share=1.-smoothstep(limit-2.,limit,r);
  if (share==0.) { return float3(0.); }
 }
 // The receiver owns one cell along its strongest normal component.
 // Limit the filter there, without translating the ray. In its first
 // slab only the side faces are new, and they start at the receiver.
 let k=cone.normal_axis;
 let outward=sign(geometry[k]);
 let start=(receiver-grid.origin_cell.xyz)/pitch;
 let first=floor(outward*start[k])+1.5;
 let own_slab=k==cone.axis && outward*coord[k]<first-.5;
 if (own_slab) { coord=start; }
 coord[k]=outward*max(outward*coord[k],first);

 let n=float(asuint(g.eye_n.w)>>level);
 let q=clamp(coord,float3(.5),float3(n-.5));
 let scale=1./(n*float3(float(VOXEL_FACES),float(g.count),1.));
 let uvw=q*scale+float3(0.,float(c)/float(g.count),0.);
 var axial=0.;
 if (!own_slab) {
  axial=atlas.SampleLevel(linearValue,uvw+float3(cone.faces[cone.axis],0.,0.),float(level)).a;
  if (axial>=1.) { return float3(share,share,0.); }
 }

 // Sample the two side faces from the entrance of the slab.
 // Projecting both coordinates past a corner sees through the joint.
 // Along the march axis use the midpoint of the open interval.
 var entry=coord-.5*cone.slope;
 entry[k]=outward*max(outward*entry[k],first);
 entry[cone.axis]=q[cone.axis]-.5*cone.slope[cone.axis]*axial;
 entry=clamp(entry,float3(.5),float3(n-.5));
 let lateral=uvw+(entry-q)*scale;
 // A coarse texel or a joint can contain several surfaces. Only
 // project an isolated fine layer. Fade over the octave centred on
 // a one-cell radius, ending at the first mip change (sqrt(2)).
 // One quantum of axial coverage (R8) closes the joint.
 let radius=abs(p[cone.axis]-receiver[cone.axis])*cone.growth/pitch;
 let spread=max(2.*cone.growth,.70710678*radius);
 let focus=select(own_slab || level+c>0u,0.,(1.-saturate(255.*axial))*(1.-smoothstep(.5,1.,spread)));
 let sides=voxel_sky_side(atlas,linearValue,cone,0u,level,q,entry,lateral,scale,n,outward,first,focus)
          +voxel_sky_side(atlas,linearValue,cone,1u,level,q,entry,lateral,scale,n,outward,first,focus)
          +voxel_sky_side(atlas,linearValue,cone,2u,level,q,entry,lateral,scale,n,outward,first,focus);
 return float3(share*axial,share,share*sides);
}
float voxel_sky(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 receiver,float3 geometry,float4 sky) {
 let d=sky.xyz;
 let alpha=sky.w;
 let base=g.cascades[0].origin_cell.w;
 let limit=.5*float(asuint(g.eye_n.w));
 let axis=voxel_major_axis(abs(d));
 let stride=1./abs(d[axis]);
 let faces=(float3(0.,2.,4.)+select(d>float3(0.),float3(1.),float3(0.)))/float(VOXEL_FACES);
 // Suppress the spurious signed face of a tangent ray within the
 // precision of the half-float G-buffer normal.
 let projection=smoothstep(float3(.5/1024.),float3(2./1024.),abs(d));
 let slope=d*stride;
 let growth=alpha*stride;
 // Coverage weights use half-cell units. As the cone advances one
 // slice, its outer edge moves by the ray slope plus radial growth.
 let span=saturate(2.*(abs(slope)+growth));
 let drift=abs(d)/max(2.*alpha,1e-6);
 // On a transverse face, the smaller remaining slope measures
 // drift toward the other side of a corner. Limit the projection to
 // two cells of travel (half a layer at 1/4 cell per slice). Near
 // a corner, tighten to one. Smoothly reach full weight as the
 // maximum displacement falls to 3/4 of that bound.
 let rate=abs(slope);
 let limit_rate=clamp(2.*min(rate.yzx,rate.zxy),float3(.25),float3(.5));
 let alignment=smoothstep(limit_rate,(4./3.)*limit_rate,rate);
 let cone=SkyCone(axis,voxel_major_axis(abs(geometry)),slope,faces,projection,alignment,span,drift,growth);
 let outer=g.cascades[g.count-1u].origin_cell;
 let last=outer.xyz+select(d>float3(0.),float3(outer.w*float(asuint(g.eye_n.w))),float3(0.));
 let exit=abs(last-receiver)/max(abs(d),float3(1e-20));
 let max_dist=min(exit.x,min(exit.y,exit.z));
 // Measure slice boundaries in finest cells from the outer grid.
 // All cascades snap to multiples of eight cells, so mip boundaries
 // are nested. Only widen a footprint at an aligned boundary: each
 // previously integrated slice then stays behind the cursor.
 let start=abs(receiver[axis]-outer.xyz[axis])/base;
 let origin=select(d[axis]>0.,start,outer.w*float(asuint(g.eye_n.w))/base-start);
 var cursor=uint(floor(origin));
 var visibility=1.;
 var transverse=abs(d);
 transverse[axis]=0.;
 let side_rate=max(transverse.x,max(transverse.y,transverse.z));
 var through=1.;
 var front=0.;
 var side=0.;
 var hit_dist=0.;
 var hit_pitch=0.;
 var gap=false;
 var axial=0.;
 var last_width=0u;
 // A ray crosses at most n dominant-axis slices of each cascade.
 for(var i=0u;i<VOXEL_CASCADES*48u;i++){
  let dist=max(0.,float(cursor)+.5-origin)*base*stride;
  if (visibility<.005 || dist>=max_dist) { break; }
  let p=receiver+d*dist;
  let r=voxel_radius(g,p);
  let c_r=uint(r>=limit*base)+uint(r>=2.*limit*base)+uint(r>=4.*limit*base);
  let c=min(g.count-1u,c_r);
  let cell=g.cascades[c].origin_cell.w;
  // Linear filtering has support out to one texel. Select the nearest
  // width in log space at the centre of the candidate slab. For width
  // 2s the boundary is radius + s * growth > sqrt(2) * s.
  let radius=(float(cursor)-origin)*base*cone.growth;
  let threshold=(1.41421356-cone.growth)*cell;
  // Keep the two-sided footprint within a brick. On the outermost
  // grid there is no coarser estimate, so respect its snap margin.
  let wanted=uint(radius>threshold)+uint(radius>2.*threshold && c+1u<g.count);
  let aligned=uint(firstbitlow(cursor|(1u<<(VOXEL_CASCADES-1u+VOXEL_LAST_MIP))));
  let allowed=select(axial>0.,min(aligned,last_width),aligned);
  let level=min(wanted,max(c,allowed)-c);
  let a=voxel_sky_cone_tap(atlas,linearValue,g,c,receiver,p,geometry,cone,level);
  var tap=a.xz;
  let blend=a.y<.995 && c+1u<g.count;
  if (blend) {
   let b=voxel_sky_cone_tap(atlas,linearValue,g,c+1u,receiver,p,geometry,cone,max(level,1u)-1u);
   tap+=(1.-a.y)*b.xz;
  }
  // Only equal-width, disjoint slices can add projected area.
  // A width change can sample the same face again. Keep the
  // strongest estimate until a real gap starts a new blocker.
  if (last_width!=level+c || tap.x==0. || (level==0u && blend)) { axial=0.; }
  axial+=tap.x;
  last_width=level+c;
  // A transverse face can re-enter the filter after an empty step
  // at a mip transition. Its two-cell support must clear before the
  // next side blocker can attenuate the transmitted light again.
  let occupied=tap.x+tap.y>0.;
  let support=cell*float(1u<<max(level,uint(blend)));
  let separate=hit_pitch==support || (dist-hit_dist)*side_rate>=2.*max(support,hit_pitch);
  if (gap && occupied && (side==0. || tap.y==0. || separate)) {
   through=visibility;
   front=0.;
   side=0.;
  }
  gap=!occupied;
  if (occupied) { hit_dist=dist; hit_pitch=support; }
  front=max(front,axial);
  side=max(side,tap.y);
  visibility=through*(1.-saturate(front+side));
  let width=1u<<(level+c);
  cursor=(cursor|(width-1u))+1u;
 }
 return visibility;
}
