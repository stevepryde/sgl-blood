// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Cone quadrature and footprint march adapted from Godot ed1daf0 (MIT),
// servers/rendering/renderer_rd/shaders/environment/{gi,voxel_gi}.glsl.
// Signed slices and L1 normalization after Wicked Engine 4323a33 (MIT),
// WickedEngine/shaders/{voxelConeTracingHF.hlsli,vxgi_temporalCS.hlsl}.
// Crassin et al. 2011, Interactive Indirect Illumination Using Voxel Cone
// Tracing. Premultiplied rgb, opacity in a. No frame phase or light history.

static const uint VOXEL_LAST_MIP = 3u;
float4 voxel_level(Texture3D<float4> atlas,SamplerState linearValue,uint c,float3 centre,float3 d,uint level,float3 axial,float3 dims,float taper) {
 // Clamp at this mip so neighbouring signs and cascades cannot bleed.
 let side=dims.z;
 let inv_dims=1./dims;
 let p=clamp(centre,float3(.5),float3(side-.5))+float3(0.,side*float(c),0.);
 let f=float3(0.,2.,4.)+select(d>float3(0.), float3(1.), float3(0.));
 let w=abs(d);
 let q=clamp(axial,float3(.5),float3(side-.5))+float3(0.,side*float(c),0.);
 let a=atlas.SampleLevel(linearValue, (float3(q.x,p.y,p.z)+float3(side*f.x,0.,0.))*inv_dims, float(level));
 let b=atlas.SampleLevel(linearValue, (float3(p.x,q.y,p.z)+float3(side*f.y,0.,0.))*inv_dims, float(level));
 let z=atlas.SampleLevel(linearValue, (float3(p.xy,q.z)+float3(side*f.z,0.,0.))*inv_dims, float(level));
 // A sheet covers its projected footprint even when the other axes
 // are empty. Blend the premultiplied colours over occupied area only.
 let opacity=float3(a.a,b.a,z.a);
 // Suppress faces tangent to the ray. Broad diffuse cones taper
 // up to the weakest dominant axis, glossy rays only near tangency.
 let projected=opacity*smoothstep(float3(0.),float3(taper),w);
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
 let value=voxel_level(atlas,linearValue,c,(centre-grid.origin_cell.xyz)/pitch,d,level,(q-grid.origin_cell.xyz)/pitch,dims,.57735027);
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

// Wide cones straddle both signs near tangency. The directed contribution
// fades smoothly to zero across the sign change, leaving the same mean.
float4 glossy_face(Texture3D<float4> atlas,SamplerState linearValue,float3 uvw,float3 inv_dims,float side,float face,float opposite,float mask,float sym,uint level) {
 let t=atlas.SampleLevel(linearValue,(uvw+float3(side*face,0.,0.))*inv_dims,float(level));
 if (sym<=0.) { return t; }
 let other=atlas.SampleLevel(linearValue,(uvw+float3(side*opposite,0.,0.))*inv_dims,float(level));
 return (mask*t+sym*.5*(t+other))/(mask+sym);
}

float4 glossy_level(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,uint c,float3 receiver,float3 geometry,float3 p,float3 d,float dist,float step_pitch,float cone_alpha,float handoff,uint level) {
 let grid=g.cascades[c];
 let cell=grid.origin_cell.w;
 let pitch=cell*float(1u<<level);
 let side=float(asuint(g.eye_n.w)>>level);
 let inv_dims=1./(side*float3(float(VOXEL_FACES),float(g.count),1.));
 let y_off=float3(0.,side*float(c),0.);
 // Perpendicular faces only clear mip-0 half-texel support for narrow cones;
 // the receiver's own normal axis and wide symmetric faces clear the full
 // mip-level trilinear tent (1.5 * pitch) so slabs never self-occlude.
 let f=float3(0.,2.,4.)+select(d>float3(0.), float3(1.), float3(0.));
 let opposite=float3(1.,5.,9.)-f;
 let w=abs(d);
 let mask=smoothstep(float3(.003),float3(.02),w);
 let spread=smoothstep(.20,.50,cone_alpha);
 let sym=spread*(float3(1.)-mask);
 let axial_n=max(abs(geometry.x),max(abs(geometry.y),abs(geometry.z)));
 let inv_n=1./max(axial_n,1e-4);
 let gn=abs(geometry)*inv_n;
 let along_n=dot(p-receiver,geometry);
 let clr=(float3(1.5*cell)+1.5*(pitch-cell)*max(gn,float3(spread)))*inv_n;
 let lift=max(float3(0.),clr-float3(along_n));
 let uvw_x=clamp(((p+geometry*lift.x)-grid.origin_cell.xyz)/pitch,float3(.5),float3(side-.5));
 let uvw_y=clamp(((p+geometry*lift.y)-grid.origin_cell.xyz)/pitch,float3(.5),float3(side-.5));
 let uvw_z=clamp(((p+geometry*lift.z)-grid.origin_cell.xyz)/pitch,float3(.5),float3(side-.5));
 let eff_ratio=lerp(w,float3(1.),spread);
 let w_eff=mask+sym;
 var a=glossy_face(atlas,linearValue,uvw_x+y_off,inv_dims,side,f.x,opposite.x,mask.x,sym.x,level);
 var b=glossy_face(atlas,linearValue,uvw_y+y_off,inv_dims,side,f.y,opposite.y,mask.y,sym.y,level);
 var z=glossy_face(atlas,linearValue,uvw_z+y_off,inv_dims,side,f.z,opposite.z,mask.z,sym.z,level);
 let raw_w=float3(a.a,b.a,z.a)*w_eff;
 let raw_sum=raw_w.x+raw_w.y+raw_w.z;
 if (raw_sum<=1e-20) { return float4(0.); }
 // Restore axial planar coverage where tent peaks cannot align: near-wall starts,
 // multi-face corner joints (> 1/255 RGBA8 quantum), and grazing slab skims.
 let tent=float3(.5)+abs(frac(float3(uvw_x.x,uvw_y.y,uvw_z.z)-float3(.5))-float3(.5));
 let near=max(saturate(1.5-dist/pitch),max(saturate(step_pitch/pitch-1.),handoff));
 let grazing=.85*(float3(1.)-smoothstep(float3(.40),float3(.65),eff_ratio));
 let joint=smoothstep(float3(0.),float3(.004),float3(raw_sum)-raw_w);
 // The farther texel contributes at most 1-tent. Any excess must
 // come from the nearer texel. Project that lower bound along the
 // ray: the distance we can miss its centre by scales with axial speed.
 let coverage=max(float3(0.),raw_w-(float3(1.)-tent))/tent;
 let ck=max(max(float3(near),coverage*eff_ratio),max(grazing,joint));
 let denom=float3(1.)-ck+ck*tent;
 a*=min(1./denom.x,1./max(a.a,1e-20));
 b*=min(1./denom.y,1./max(b.a,1e-20));
 z*=min(1./denom.z,1./max(z.a,1e-20));
 let weighted=float3(a.a,b.a,z.a)*w_eff;
 let area=weighted.x+weighted.y+weighted.z;
 let sum_a=saturate(area);
 let peak=max(weighted.x,max(weighted.y,max(weighted.z,1e-20)));
 let step_ratio=(dot(weighted,eff_ratio)/peak)*(step_pitch/pitch);
 let open=max(1.-sum_a,0.);
 let alpha=select(step_ratio>0., select(open>0., 1.-pow(max(open,1e-30),step_ratio), 1.), 0.);
 let rgb=(a.rgb*w_eff.x+b.rgb*w_eff.y+z.rgb*w_eff.z)*(alpha/max(area,1e-20));
 return float4(rgb,alpha);
}
float4 glossy_sample(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,uint c,float3 receiver,float3 geometry,float3 p,float3 d,float dist,float step_pitch,float cone_alpha,float handoff,float lod) {
 let l0=uint(floor(lod));
 let fl=frac(lod);
 let a=glossy_level(atlas,linearValue,g,c,receiver,geometry,p,d,dist,step_pitch,cone_alpha,handoff,l0);
 if (fl==0.) { return a; }
 let b=glossy_level(atlas,linearValue,g,c,receiver,geometry,p,d,dist,step_pitch,cone_alpha,handoff,min(l0+1u,VOXEL_LAST_MIP));
 return lerp(a,b,fl);
}

// Mip 4 records one bit per eight-cell region. Verify every region the
// trilinear support touches, then skip to half a texel before exit.
bool glossy_region_empty(Texture3D<float4> atlas,int n,uint c,int3 region) {
 if (any(region<int3(0)) || any(region>=int3(n>>3))) { return false; }
 let block=((region<<int3(3))+int3(0,n*int(c),0))>>int3(2);
 let bits=uint(atlas.Load(int4(block>>int3(2), int(VOXEL_LAST_MIP+1u))).a);
 let low=uint3(block>>int3(1))&uint3(1u);
 let bit=low.x+2u*low.y+4u*low.z;
 return (bits&(1u<<bit))==0u;
}
float glossy_skip(Texture3D<float4> atlas,VoxelGiUniform g,uint c,float3 p,float3 d) {
 let grid=g.cascades[c];
 let n=int(asuint(g.eye_n.w));
 let q=(p-grid.origin_cell.xyz)/grid.origin_cell.w;
 if (any(q<float3(.5)) || any(q>float3(float(n)-.5))) { return 0.; }
 let r0=int3(floor(q-.5))>>int3(3);
 let r1=int3(floor(q+.5))>>int3(3);
 for(var rz=r0.z;rz<=r1.z;rz++){
  for(var ry=r0.y;ry<=r1.y;ry++){
   for(var rx=r0.x;rx<=r1.x;rx++){
    if (!glossy_region_empty(atlas,n,c,int3(rx,ry,rz))) { return 0.; }
   }
  }
 }
 let edge=select(d>float3(0.), float3(r1+int3(1))*8.-.5, float3(r0)*8.+.5);
 let travel=select(d!=float3(0.), (edge-q)/d, float3(1e30));
 return max(0.,min(travel.x,min(travel.y,travel.z)))*grid.origin_cell.w;
}

// Triangle-inequality bound |p - eye| + |eye - center| stays inside the grid
// and is C0-continuous across 8-cell brick snaps while keeping full centered reach.
float glossy_radius(VoxelGiUniform g,uint c,float3 p) {
 let grid=g.cascades[c];
 let half_span=.5*float(asuint(g.eye_n.w))*grid.origin_cell.w;
 let center=grid.origin_cell.xyz+float3(half_span);
 let v=abs(p-g.eye_n.xyz)+abs(g.eye_n.xyz-center);
 return max(v.x,max(v.y,v.z));
}
float glossy_share(VoxelGiUniform g,uint c,float3 receiver,float3 geometry,float axial_n,float3 p,float diameter,float max_scale) {
 let cell=g.cascades[c].origin_cell.w;
 let half_n=.5*float(asuint(g.eye_n.w));
 let pitch_b=clamp(2.*diameter,cell,cell*max_scale);
 let lift=max(0.,1.5*pitch_b/max(axial_n,1e-4)-dot(p-receiver,geometry));
 let reach=max(glossy_radius(g,c,p),glossy_radius(g,c,p+geometry*lift))+.5*pitch_b;
 return 1.-smoothstep(half_n-2.,half_n,reach/cell);
}

float4 voxel_sky(Texture3D<float4> atlas,SamplerState linearValue,VoxelGiUniform g,float3 receiver,float3 geometry,float4 sky) {
 let d=sky.xyz;
 let n=float(asuint(g.eye_n.w));
 let half_n=.5*n;
 let snap=.5*float(asuint(g.eye_n.w)-VOXEL_BRICK);
 let max_lod=min(float(VOXEL_LAST_MIP),floor(log2(max(.5*(snap-2.),1.))));
 let max_scale=exp2(max_lod);
 let base_cell=g.cascades[0].origin_cell.w;
 let axial_n=max(abs(geometry.x),max(abs(geometry.y),abs(geometry.z)));
 var dist=0.;
 var acc=float4(0.);
 // Global supremum across a 48^3 x 4 High clipmap along a zero-skip 3D space
 // diagonal is 564 steps (sqrt(3) Euclidean-to-Linf factor). Normal rays exit
 // early via glossy_skip, acc.a >= .995, or c >= g.count.
 for(var i=0u;i<576u;i++){
  let p=receiver+d*dist;
  let raw_diam=min(2.*sky.w*dist,(2./3.)*max(dot(p-receiver,geometry)*axial_n,1.5*base_cell));
  var c=0u;
  var share=0.;
  for(;c<g.count;c++){
   share=glossy_share(g,c,receiver,geometry,axial_n,p,raw_diam,max_scale);
   if (share>0.) { break; }
  }
  if (c>=g.count) { break; }
  let cell=g.cascades[c].origin_cell.w;
  let next_cell=g.cascades[min(c+1u,g.count-1u)].origin_cell.w;
  let pitch=lerp(next_cell,cell,share);
  let diameter=min(raw_diam,pitch*max_scale);
  let step_pitch=max(diameter,pitch);
  let lod=clamp(log2(max(diameter/cell,1.)),0.,max_lod);
  if (lod==0. && share>=1. && dot(d,geometry)>=0. && dot(p-receiver,geometry)>=1.5*cell/max(axial_n,1e-4)) {
   let skip=glossy_skip(atlas,g,c,p,d);
   if (skip>0.) {
    let r=glossy_radius(g,c,p);
    let until_blend=min((half_n-2.5)*cell-r,.25*cell/max(sky.w,1e-6)-dist);
    dist+=max(.35*step_pitch,min(skip,max(0.,until_blend)));
    continue;
   }
  }
  let inner_handoff=select(c+1u<g.count,1.-share,0.);
  var tap=glossy_sample(atlas,linearValue,g,c,receiver,geometry,p,d,dist,step_pitch,sky.w,inner_handoff,lod);
  if (share<1.) {
   if (c+1u<g.count) {
    let outer_lod=clamp(log2(max(diameter/(2.*cell),1.)),0.,max_lod);
    let outer_tap=glossy_sample(atlas,linearValue,g,c+1u,receiver,geometry,p,d,dist,max(diameter,2.*cell),sky.w,share,outer_lod);
    tap=lerp(outer_tap,tap,share);
   } else {
    tap*=share;
   }
  }
  acc=voxel_over(acc,tap);
  if (acc.a>=.995) { break; }
  dist+=.35*step_pitch;
 }
 return float4(acc.rgb,1.-saturate(acc.a));
}
