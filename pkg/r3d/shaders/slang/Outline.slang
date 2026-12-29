// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Expanded back faces after deformation, adapted from Three.js r187
// 7e89746a687bb88271253698fa108b1dd59825d0 examples/jsm/effects/OutlineEffect.js.
// Copyright © 2010-2026 three.js authors. MIT, see ../../LICENSE-three.txt.
// Use the projection differential in physical output pixels. Preserve z,w.
[[vk::binding(20, 3)]] StructuredBuffer<uint> outline_words;
struct OutlineInk { float3 color;float width;float2 limits; };
[[vk::binding(21, 3)]] ConstantBuffer<OutlineInk> ink;
// A u32-addressed table needs at most 32 halvings. A directory miss
// or invalid stream emits a dummy vertex, never a different mesh's ink.
static const uint OUTLINE_SEARCH_STEPS=32u;
static const uint OUTLINE_DIRECTORY_STRIDE=6u;
struct OutlineStream {uint start;uint vertices;uint end;uint indices;bool deforming;};
OutlineStream outline_stream(uint mesh) {
 let size=outline_length();
 if (size==0u) { return OutlineStream(); }
 var lo=0u;
 var hi=outline_words[0];
 if (hi>(size-1u)/OUTLINE_DIRECTORY_STRIDE) {return OutlineStream();}
 for(var step=0u;step<OUTLINE_SEARCH_STEPS;step++){
  if (lo>=hi) {break;}
  let mid=lo+(hi-lo)/2u;
  let at=1u+mid*OUTLINE_DIRECTORY_STRIDE;
  let key=outline_words[at];
  if (key==mesh) {
   let start=outline_words[at+1u];
   let count=outline_words[at+2u];
   let end=outline_words[at+3u];
   if (start<1u+OUTLINE_DIRECTORY_STRIDE*outline_words[0] || end>size || end<=start || count>end-start) {break;}
   let kind=outline_words[at+5u];
   if (kind>1u || (kind==1u && !deformed_vertices)) {break;}
   return OutlineStream(start,count,end,outline_words[at+4u],kind==1u);
  }
  if (key<mesh) {lo=mid+1u;}else{hi=mid;}
 }
 return OutlineStream();
}
float3 outline_scaled_edge(float3 e) {
 let s=max(abs(e.x),max(abs(e.y),abs(e.z)));
 let bits=asuint(s);
 if (bits==0u || (bits&0x7f800000u)==0x7f800000u) {return float3(0.);}
 var v=e;
 var exp=int((bits>>23u)&0xffu);
 if (exp==0) {
  v=ldexp(v,int3(64));
  let ls=max(abs(v.x),max(abs(v.y),abs(v.z)));
  let lbits=asuint(ls);
  if (lbits==0u || (lbits&0x7f800000u)==0x7f800000u) {return float3(0.);}
  exp=int((lbits>>23u)&0xffu);
 }
 // Shift exponent to [2, 4) with shift in [-126, 127], inside WGSL's
 // exact ldexp range, so cross/dot/length never overflow or underflow.
 return ldexp(v,int3(128-exp));
}
struct ExpF { float m;int e; };
ExpF expf_norm(float v,int e) {
 let bits=asuint(abs(v));
 if (bits==0u || (bits&0x7f800000u)==0x7f800000u) {return ExpF(0.,0);}
 var x=v;
 var ex=int((bits>>23u)&0xffu);
 var shift=0;
 if (ex==0) {
  x=ldexp(x,64);
  let lbits=asuint(abs(x));
  if (lbits==0u || (lbits&0x7f800000u)==0x7f800000u) {return ExpF(0.,0);}
  ex=int((lbits>>23u)&0xffu);
  shift=64;
 }
 // Normalize |m| into [2, 4) with shift in [-126, 127] and signed i32 exponent.
 return ExpF(ldexp(x,128-ex),e+(ex-128)-shift);
}
ExpF expf_from(float v) {return expf_norm(v,0);}
float outline_ldexp_f32(float v,int e) {
 if (e<=-150) {return 0.;}
 if (e<-126) {return ldexp(ldexp(v,-64),e+64);}
 return ldexp(v,e);
}
ExpF expf_mul(ExpF a,ExpF b) {
 if (a.m==0. || b.m==0.) {return ExpF(0.,0);}
 return expf_norm(a.m*b.m,a.e+b.e);
}
ExpF expf_add(ExpF a,ExpF b) {
 if (a.m==0.) {return b;}
 if (b.m==0.) {return a;}
 if (a.e>=b.e) {
  return expf_norm(a.m+outline_ldexp_f32(b.m,b.e-a.e),a.e);
 }
 return expf_norm(b.m+outline_ldexp_f32(a.m,a.e-b.e),b.e);
}
ExpF expf_sub(ExpF a,ExpF b) {return expf_add(a,ExpF(-b.m,b.e));}
ExpF expf_add3(ExpF a_in,ExpF b_in,ExpF c_in) {
 var a=a_in;
 var b=b_in;
 var c=c_in;
 if (a.m==0.) {return expf_add(b,c);}
 if (b.m==0.) {return expf_add(a,c);}
 if (c.m==0.) {return expf_add(a,b);}
 // Sum the two largest-exponent terms first so equal-magnitude cancellation
 // preserves a smaller third term.
 if (b.e<c.e) {let t=b;b=c;c=t;}
 if (a.e<b.e) {let t=a;a=b;b=t;}
 if (b.e<c.e) {let t=b;b=c;c=t;}
 return expf_add(expf_add(a,b),c);
}
struct Df { float hi;float lo; };
struct Df3 { Df x;Df y;Df z; };
Df df_two_sum(float a,float b) {
 let s=a+b;
 let v=s-a;
 return Df(s,(a-(s-v))+(b-v));
}
Df df_two_diff(float a,float b) {
 let s=a-b;
 let v=s-a;
 return Df(s,(a-(s-v))-(b+v));
}
Df df_add(Df a,Df b) {
 let s=df_two_sum(a.hi,b.hi);
 let t=df_two_sum(a.lo,b.lo);
 let c=df_two_sum(s.hi,s.lo+t.hi);
 return df_two_sum(c.hi,c.lo+t.lo);
}
Df df_sub(Df a,Df b) {return df_add(a,Df(-b.hi,-b.lo));}
Df df_split(float a) {
 let c=4097.*a;
 let hi=c-(c-a);
 return Df(hi,a-hi);
}
Df df_two_prod(float a,float b) {
 let p=a*b;
 let sa=df_split(a);
 let sb=df_split(b);
 let err=((sa.hi*sb.hi-p)+sa.hi*sb.lo+sa.lo*sb.hi)+sa.lo*sb.lo;
 return Df(p,err);
}
Df df_mul(Df a,Df b) {
 let p=df_two_prod(a.hi,b.hi);
 let t=(a.hi*b.lo+a.lo*b.hi)+a.lo*b.lo;
 return df_two_sum(p.hi,p.lo+t);
}
Df df_mul_f32(Df a,float b) {
 let p=df_two_prod(a.hi,b);
 return df_two_sum(p.hi,p.lo+a.lo*b);
}
Df3 df3_zero() {let z=Df(0.,0.);return Df3(z,z,z);}
Df3 df3_add(Df3 a,Df3 b) {return Df3(df_add(a.x,b.x),df_add(a.y,b.y),df_add(a.z,b.z));}
Df3 df3_diff(float3 a,float3 b) {
 return Df3(df_two_diff(a.x,b.x),df_two_diff(a.y,b.y),df_two_diff(a.z,b.z));
}
Df3 df3_scale(Df3 e) {
 let hi=float3(e.x.hi,e.y.hi,e.z.hi);
 let s=max(abs(hi.x),max(abs(hi.y),abs(hi.z)));
 let bits=asuint(s);
 if (bits==0u || (bits&0x7f800000u)==0x7f800000u) {return df3_zero();}
 var h=hi;
 var l=float3(e.x.lo,e.y.lo,e.z.lo);
 var exp=int((bits>>23u)&0xffu);
 if (exp==0) {
  h=ldexp(h,int3(64));
  l=ldexp(l,int3(64));
  let ls=max(abs(h.x),max(abs(h.y),abs(h.z)));
  let lbits=asuint(ls);
  if (lbits==0u || (lbits&0x7f800000u)==0x7f800000u) {return df3_zero();}
  exp=int((lbits>>23u)&0xffu);
 }
 let sh=int3(128-exp);
 h=ldexp(h,sh);
 l=ldexp(l,sh);
 return Df3(Df(h.x,l.x),Df(h.y,l.y),Df(h.z,l.z));
}
Df3 df3_cross(Df3 a,Df3 b) {
 return Df3(
  df_sub(df_mul(a.y,b.z),df_mul(a.z,b.y)),
  df_sub(df_mul(a.z,b.x),df_mul(a.x,b.z)),
  df_sub(df_mul(a.x,b.y),df_mul(a.y,b.x)),
 );
}
// Six exact two-product pairs yield 12 f32 terms for Shewchuk's grow_expansion
// (fixed compile-time bound; nested inside OUTLINE_MAX_INCIDENT_FACES).
static const uint OUTLINE_EXPANSION_TERMS=12u;
bool outline_orient2d_nonzero(float u0,float v0,float u1,float v1,float u2,float v2) {
 if ((u0==u1 && u1==u2) || (v0==v1 && v1==v2)) {return false;}
 let au=outline_scaled_edge(float3(u0,u1,u2));
 let av=outline_scaled_edge(float3(v0,v1,v2));
 let p0=df_two_prod(au.y,av.z);
 let p1=df_two_prod(-au.z,av.y);
 let p2=df_two_prod(au.x,av.y);
 let p3=df_two_prod(-au.y,av.x);
 let p4=df_two_prod(au.z,av.x);
 let p5=df_two_prod(-au.x,av.z);
 float terms[12]={
  p0.lo,p0.hi,p1.lo,p1.hi,p2.lo,p2.hi,p3.lo,p3.hi,p4.lo,p4.hi,p5.lo,p5.hi,
 };
 float exp[12]={};
 var len=0u;
 for(var t=0u;t<OUTLINE_EXPANSION_TERMS;t++){
  var q=terms[t];
  if (q==0.) {continue;}
  for(var i=0u;i<OUTLINE_EXPANSION_TERMS;i++){
   if (i>=len) {break;}
   let s=df_two_sum(q,exp[i]);
   q=s.hi;
   exp[i]=s.lo;
  }
  exp[len]=q;
  len+=1u;
 }
 for(var i=0u;i<OUTLINE_EXPANSION_TERMS;i++){
  if (i<len && exp[i]!=0.) {return true;}
 }
 return false;
}
Df df_sqrt(Df a) {
 let x=sqrt(a.hi);
 let r=df_sub(a,df_two_prod(x,x));
 return df_two_sum(x,(r.hi+r.lo)/(2.*x));
}
Df df_recip(Df a) {
 let q=1./a.hi;
 let r=df_sub(Df(1.,0.),df_mul_f32(a,q));
 return df_two_sum(q,(r.hi+r.lo)*q);
}
Df df_ldexp(Df a,int e) {
 if (e>126) {
  let m=Df(ldexp(a.hi,64),ldexp(a.lo,64));
  return Df(ldexp(m.hi,e-64),ldexp(m.lo,e-64));
 }
 if (e<-126) {
  let m=Df(ldexp(a.hi,-64),ldexp(a.lo,-64));
  return Df(ldexp(m.hi,e+64),ldexp(m.lo,e+64));
 }
 return Df(ldexp(a.hi,e),ldexp(a.lo,e));
}
Df df_half_atan(Df t) {
 let denom=df_add(Df(1.,0.),df_sqrt(df_add(Df(1.,0.),df_mul(t,t))));
 return df_mul(t,df_recip(denom));
}
Df df_atan2(Df y_in,Df x_in) {
 let ms=max(abs(x_in.hi),abs(y_in.hi));
 let mbits=asuint(ms);
 if (mbits==0u || (mbits&0x7f800000u)==0x7f800000u) {return Df(0.,0.);}
 var x=x_in;
 var y=y_in;
 var mexp=int((mbits>>23u)&0xffu);
 if (mexp==0) {
  x=df_ldexp(x,64);
  y=df_ldexp(y,64);
  let lbits=asuint(max(abs(x.hi),abs(y.hi)));
  if (lbits==0u || (lbits&0x7f800000u)==0x7f800000u) {return Df(0.,0.);}
  mexp=int((lbits>>23u)&0xffu);
 }
 let sh=128-mexp;
 x=df_ldexp(x,sh);
 y=df_ldexp(y,sh);
 let neg_x=x.hi<0. || (x.hi==0. && x.lo<0.);
 var ax=x;
 if (neg_x) {ax=Df(-x.hi,-x.lo);}
 let neg_y=y.hi<0. || (y.hi==0. && y.lo<0.);
 var ay=y;
 if (neg_y) {ay=Df(-y.hi,-y.lo);}
 let swap=ay.hi>ax.hi || (ay.hi==ax.hi && ay.lo>ax.lo);
 var num=ay;
 var den=ax;
 if (swap) {
  num=ax;
  den=ay;
 }
 let t=df_mul(num,df_recip(den));
 let u=df_half_atan(df_half_atan(df_half_atan(t)));
 let u2=df_mul(u,u);
 var p=Df(0.0769230798,-2.86560797e-09);
 p=df_add(Df(-0.0909090936,2.70930212e-09),df_mul(u2,p));
 p=df_add(Df(0.111111112,-8.27842295e-10),df_mul(u2,p));
 p=df_add(Df(-0.142857149,6.386212e-09),df_mul(u2,p));
 p=df_add(Df(0.200000003,-2.98023228e-09),df_mul(u2,p));
 p=df_add(Df(-0.333333343,9.93410776e-09),df_mul(u2,p));
 p=df_add(Df(1.,0.),df_mul(u2,p));
 var ang=df_ldexp(df_mul(u,p),3);
 if (swap) {ang=df_sub(Df(1.57079637,-4.37113883e-08),ang);}
 if (neg_x) {ang=df_sub(Df(3.14159274,-8.74227766e-08),ang);}
 return ang;
}
Df3 outline_face_local(float3 p0,float3 p1,float3 p2) {
 let pm=max(max(abs(p0),abs(p1)),abs(p2));
 let ps=max(pm.x,max(pm.y,pm.z));
 let pbits=asuint(ps);
 if (pbits==0u || (pbits&0x7f800000u)==0x7f800000u) {return df3_zero();}
 // Reject exactly collinear local triangles before f32 subtraction.
 if (!outline_orient2d_nonzero(p0.y,p0.z,p1.y,p1.z,p2.y,p2.z)
  && !outline_orient2d_nonzero(p0.z,p0.x,p1.z,p1.x,p2.z,p2.x)
  && !outline_orient2d_nonzero(p0.x,p0.y,p1.x,p1.y,p2.x,p2.y)) {
  return df3_zero();
 }
 var q0=p0;
 var q1=p1;
 var q2=p2;
 let pexp=int((pbits>>23u)&0xffu);
 if (pexp>=253) {
  q0=ldexp(q0,int3(-2));
  q1=ldexp(q1,int3(-2));
  q2=ldexp(q2,int3(-2));
 }else if (pexp<=1) {
  q0=ldexp(q0,int3(64));
  q1=ldexp(q1,int3(64));
  q2=ldexp(q2,int3(64));
 }
 let ula=df3_scale(df3_diff(q1,q0));
 let ulb=df3_scale(df3_diff(q2,q0));
 let wn=df3_cross(ula,ulb);
 let nh=float3(wn.x.hi,wn.y.hi,wn.z.hi);
 let s=max(abs(nh.x),max(abs(nh.y),abs(nh.z)));
 let sbits=asuint(s);
 if (sbits==0u || (sbits&0x7f800000u)==0x7f800000u) {return df3_zero();}
 // Keep full double-single precision through normalization and atan2 so
 // nearly opposite faces preserve their low-order difference before summing.
 var sh_h=nh;
 var sh_l=float3(wn.x.lo,wn.y.lo,wn.z.lo);
 var swn_exp=int((sbits>>23u)&0xffu);
 var lifted=false;
 if (swn_exp==0) {
  sh_h=ldexp(sh_h,int3(64));
  sh_l=ldexp(sh_l,int3(64));
  let ls=max(abs(sh_h.x),max(abs(sh_h.y),abs(sh_h.z)));
  let lbits=asuint(ls);
  if (lbits==0u || (lbits&0x7f800000u)==0x7f800000u) {return df3_zero();}
  swn_exp=int((lbits>>23u)&0xffu);
  lifted=true;
 }
 let swn_sh=128-swn_exp;
 sh_h=ldexp(sh_h,int3(swn_sh));
 sh_l=ldexp(sh_l,int3(swn_sh));
 let swn=Df3(Df(sh_h.x,sh_l.x),Df(sh_h.y,sh_l.y),Df(sh_h.z,sh_l.z));
 let len2=df_add(df_add(df_mul(swn.x,swn.x),df_mul(swn.y,swn.y)),df_mul(swn.z,swn.z));
 if (len2.hi<=0.) {return df3_zero();}
 let len_swn=df_sqrt(len2);
 let inv=df_recip(len_swn);
 var area=df_ldexp(len_swn,-swn_sh);
 if (lifted) {area=df_ldexp(area,-64);}
 let d=df_add(df_add(df_mul(ula.x,ulb.x),df_mul(ula.y,ulb.y)),df_mul(ula.z,ulb.z));
 let angle=df_atan2(area,d);
 return Df3(
  df_mul(df_mul(swn.x,inv),angle),
  df_mul(df_mul(swn.y,inv),angle),
  df_mul(df_mul(swn.z,inv),angle),
 );
}
float2 outline_world_offset(float4 c,float4x4 pv,float3 normal) {
 if (c.w<=1e-12) {return float2(0.);}
 let scaled=outline_scaled_edge(normal);
 if (dot(scaled,scaled)<=0.) {return float2(0.);}
 let d=mul(float4(normalize(scaled),0.),pv);
 return outline_project(c,d,view.output_size,ink.width,ink.limits);
}
ExpF outline_cofactor_axis(
 ExpF a0,ExpF b0,ExpF c0,ExpF d0,ExpF sx,
 ExpF a1,ExpF b1,ExpF c1,ExpF d1,ExpF sy,
 ExpF a2,ExpF b2,ExpF c2,ExpF d2,ExpF sz) {
 let t0=expf_mul(expf_sub(expf_mul(a0,b0),expf_mul(c0,d0)),sx);
 let t1=expf_mul(expf_sub(expf_mul(a1,b1),expf_mul(c1,d1)),sy);
 let t2=expf_mul(expf_sub(expf_mul(a2,b2),expf_mul(c2,d2)),sz);
 return expf_add3(t0,t1,t2);
}
float2 outline_offset(float4 c,float4x4 pv,float4x4 model,float3 n,bool mirrored) {
 if (c.w<=1e-12) {return float2(0.);}
 let scaled=outline_scaled_edge(n);
 if (dot(scaled,scaled)<=0.) {return float2(0.);}
 let sx=expf_from(scaled.x);
 let sy=expf_from(scaled.y);
 let sz=expf_from(scaled.z);
 let m0x=expf_from(model[0].x);let m0y=expf_from(model[0].y);let m0z=expf_from(model[0].z);
 let m1x=expf_from(model[1].x);let m1y=expf_from(model[1].y);let m1z=expf_from(model[1].z);
 let m2x=expf_from(model[2].x);let m2y=expf_from(model[2].y);let m2z=expf_from(model[2].z);
 let wx=outline_cofactor_axis(m1y,m2z,m1z,m2y,sx,m2y,m0z,m2z,m0y,sy,m0y,m1z,m0z,m1y,sz);
 let wy=outline_cofactor_axis(m1z,m2x,m1x,m2z,sx,m2z,m0x,m2x,m0z,sy,m0z,m1x,m0x,m1z,sz);
 let wz=outline_cofactor_axis(m1x,m2y,m1y,m2x,sx,m2x,m0y,m2y,m0x,sy,m0x,m1y,m0y,m1x,sz);
 var e_max=-10000;
 if (wx.m!=0.) {e_max=max(e_max,wx.e);}
 if (wy.m!=0.) {e_max=max(e_max,wy.e);}
 if (wz.m!=0.) {e_max=max(e_max,wz.e);}
 if (e_max==-10000) {return float2(0.);}
 let world_n=float3(
  select(wx.m!=0., outline_ldexp_f32(wx.m,wx.e-e_max), 0.),
  select(wy.m!=0., outline_ldexp_f32(wy.m,wy.e-e_max), 0.),
  select(wz.m!=0., outline_ldexp_f32(wz.m,wz.e-e_max), 0.),
 )*select(mirrored, -1., 1.);
 return outline_world_offset(c,pv,world_n);
}
// 128 covers high-valence poles well beyond typical triangle fans.
// Larger groups are prepared empty for every seam copy.
static const uint OUTLINE_MAX_INCIDENT_FACES=128u;
static const float OUTLINE_ZERO_DIRECTION=1e-12;
[shader("vertex")]
Fragment ink_vs(uint draw_vertex : SV_VertexID,DrawInstance drawn) {
 Fragment dummy = {};
 dummy.clip=SCENE_DUMMY_CLIP;
 if (drawn_dummy(drawn,draw_vertex)) {return dummy;}
 let mesh=drawn.mesh;
 let obj=drawn.object;
 let index=drawn_index(drawn,draw_vertex);
 let stream=outline_stream(mesh);
 if (index>=stream.indices) {return dummy;}
 let vi=scene_pulled_vertex(mesh,index);
 if (vi>=stream.vertices) {return dummy;}
 let word=outline_words[stream.start+vi];
 var v=scene_source_vertex(obj,mesh,index);
 var n=float3(0.);
 var last=float3(0.);
 let object=raster_object(obj);
 let mirrored=object_mirrored(obj);
 let prev_mirrored=(object.flags&OBJECT_PREVIOUS_MIRRORED)!=0u;
 if (stream.deforming) {
  if (word<stream.vertices || word>stream.end-stream.start || stream.end-stream.start-word<2u) {return dummy;}
  let group=stream.start+word;
  let first=outline_words[group];
  let count=outline_words[group+1u];
  if (first>=stream.vertices || count>OUTLINE_MAX_INCIDENT_FACES || count>stream.end-group-2u) {return dummy;}
  v.position=scene_deformed_position(object.deformed_positions,mesh,first);
  v.previous_position=scene_deformed_position(object.previous_positions,mesh,first);
  var sum=df3_zero();
  var last_sum=df3_zero();
  var abs_sum=float3(0.);
  var last_abs_sum=float3(0.);
  for(var j=0u;j<OUTLINE_MAX_INCIDENT_FACES;j++){
   if (j>=count) {break;}
   let corner=outline_words[group+2u+j];
   if (corner>=stream.indices || corner>0xfffffffdu) {return dummy;}
   let face=corner/3u*3u;
   if (face+2u>=stream.indices) {return dummy;}
   let a=scene_pulled_vertex(mesh,face+(corner+1u)%3u);
   let b=scene_pulled_vertex(mesh,face+(corner+2u)%3u);
   if (a>=stream.vertices || b>=stream.vertices) {return dummy;}
   let cur=outline_face_local(
    v.position,
    scene_deformed_position(object.deformed_positions,mesh,a),
    scene_deformed_position(object.deformed_positions,mesh,b),
   );
   let old=outline_face_local(
    v.previous_position,
    scene_deformed_position(object.previous_positions,mesh,a),
    scene_deformed_position(object.previous_positions,mesh,b),
   );
   sum=df3_add(sum,cur);
   last_sum=df3_add(last_sum,old);
   abs_sum+=abs(float3(cur.x.hi,cur.y.hi,cur.z.hi));
   last_abs_sum+=abs(float3(old.x.hi,old.y.hi,old.z.hi));
  }
  // Drop only double-single rounding noise (~1e-14) within the shared
  // local-space zero-direction tolerance, matching rigid pack().
  let nh=float3(sum.x.hi,sum.y.hi,sum.z.hi);
  let lh=float3(last_sum.x.hi,last_sum.y.hi,last_sum.z.hi);
  n=select(abs(nh)<abs_sum*OUTLINE_ZERO_DIRECTION, float3(0.), nh);
  last=select(abs(lh)<last_abs_sum*OUTLINE_ZERO_DIRECTION, float3(0.), lh);
 }else if (word!=0x80008000u) {
  n=octahedral_decode(unpack2x16snorm(word));
  last=n;
 }
 let rest=MaterialVertex(v.position,v.normal,v.tangent,v.uv,v.color,v.shader_data,float4(0.));
 var o=vertex(obj,rest,v.uv1,v.previous_position);
 o.source_id=v.source_id;
 let c=mul(object_world_point(obj,v.position),view.stable_view_projection);
 let p=mul(mul(float4(v.previous_position,1.),object.previous_model),view.previous_view_projection);
 let offset=outline_offset(c,view.stable_view_projection,object.model,n,mirrored);
 let prev=outline_offset(p,view.previous_view_projection,object.previous_model,last,prev_mirrored);
 o.current_clip=float3(outline_add(c.xy,offset),c.w);
 o.previous_clip=float3(outline_add(p.xy,prev),p.w);
 o.clip=float4(outline_add(o.clip.xy,offset),o.clip.zw);
 return o;
}
StableOutput ink_stable(Fragment i) {
 unlit_alpha_discard(i,false);
 // Ink is a screen-space silhouette. Flipping the hull normal makes
 // underside ink face away from upward reflection rays.
 let backward=float3(view.view[0].z,view.view[1].z,view.view[2].z);
 let raw=select(projection_perspective(view.projection),view.eye_mip_bias.xyz-i.world,backward);
 let v=outline_scaled_edge(raw);
 var safe=i;
 safe.normal=select(dot(v,v)>0.,v,float3(0.,0.,-1.));
 return stable_unlit(safe,true);
}
float4 ink_color() {
 return camera_color(shade_unlit(unlit_surface(float4(ink.color,1.),float3(0.))));
}
[shader("fragment")]
FusedOpaqueOutput ink_fused_fs(Fragment i) {
 let s=ink_stable(i);
 return FusedOpaqueOutput(s.normal,s.material,s.motion,s.f0,ink_color(),float4(0.),i.source_id,s.anisotropy);
}
[shader("fragment")]
StableOutput ink_stable_fs(Fragment i) {return ink_stable(i);}
[shader("fragment")]
LegacyStableOutput ink_legacy_fs(Fragment i) {
 let s=ink_stable(i);
 return LegacyStableOutput(s.normal,s.material,s.motion,s.f0);
}
[shader("fragment")]
float4 ink_anisotropy_fs(Fragment i) : SV_Target0 {return ink_stable(i).anisotropy;}
[shader("fragment")]
SourceOutput ink_color_fs(Fragment i) {
 unlit_alpha_discard(i,false);
 return SourceOutput(ink_color(),float4(0.),fragment_velocity(i),i.source_id);
}

uint outline_length() {
 __target_switch {
  case metal: return sgl_sizes[0] / 4u;
  default:
   uint count, stride;
   outline_words.GetDimensions(count, stride);
   return count;
 }
}
