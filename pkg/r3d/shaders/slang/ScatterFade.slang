// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
static const uint SCATTER_ISQRT_STEPS=32u;
uint isqrt64(uint2 m) {
 var lo=m.x;
 var hi=m.y;
 var rem_lo=0u;
 var rem_hi=0u;
 var root=0u;
 for(var step=0u;step<SCATTER_ISQRT_STEPS;step++){
  let top2=(hi>>30u)&3u;
  hi=(hi<<2u)|(lo>>30u);
  lo=lo<<2u;
  rem_hi=(rem_hi<<2u)|(rem_lo>>30u);
  rem_lo=(rem_lo<<2u)|top2;
  let t_lo=(root<<2u)|1u;
  let t_hi=root>>30u;
  let ge=(rem_hi>t_hi)||(rem_hi==t_hi&&rem_lo>=t_lo);
  root=root<<1u;
  if (ge) {
   let bw=select(rem_lo<t_lo, 1u, 0u);
   rem_lo=rem_lo-t_lo;
   rem_hi=rem_hi-t_hi-bw;
   root|=1u;
  }
 }
 return root;
}
uint extract_word_576(uint s[18],int idx) {
 if (idx<0 || idx>=int(SCATTER_SQ_WORDS)) {return 0u;}
 return s[uint(idx)];
}
uint[18] sub_576(uint a[18],uint b[18]) {
 uint outValue[18] = {};
 var bw=0u;
 for(var i=0u;i<SCATTER_SQ_WORDS;i++){
  let sub=b[i]+bw;
  let c1=select(sub<b[i], 1u, 0u);
  let b2=select(a[i]<sub, 1u, 0u);
  outValue[i]=a[i]-sub;
  bw=c1+b2;
 }
 return outValue;
}
struct NormF { float m; int e; };
NormF norm_576(uint s[18]) {
 var top_w=0u;
 for(var i=0u;i<SCATTER_SQ_WORDS;i++){
  if (s[i]!=0u) {top_w=i;}
 }
 let lead=firstbithigh(s[top_w]);
 let bit_pos=top_w*32u+lead;
 var top32=s[top_w];
 if (lead<31u) {
  var lo_w=0u;
  if (top_w>0u) {lo_w=s[top_w-1u];}
  top32=(s[top_w]<<(31u-lead))|(lo_w>>(lead+1u));
 }
 let m=asfloat(0x3f800000u|((top32>>8u)&0x7fffffu));
 return NormF(m,int(bit_pos)-298);
}
NormF norm_f32(float v) {
 let mag=asuint(v)&0x7fffffffu;
 if (mag==0u) {return NormF(0.,-10000);}
 let exp=int(mag>>23u);
 let frac=mag&0x7fffffu;
 if (exp==0) {
  let lead=firstbithigh(frac);
  let mant=(frac<<(23u-lead))&0x7fffffu;
  return NormF(asfloat(0x3f800000u|mant),int(lead)-149);
 }
 return NormF(asfloat(0x3f800000u|frac),exp-127);
}
NormF norm_add_pos(NormF a_in,NormF b_in) {
 if (a_in.m==0.) {return b_in;}
 if (b_in.m==0.) {return a_in;}
 var a=a_in;
 var b=b_in;
 if (b.e>a.e) {let tmp=a;a=b;b=tmp;}
 let d=a.e-b.e;
 if (d>=28) {return a;}
 let s=a.m+ldexp(b.m,-d);
 if (s>=2.) {return NormF(s*0.5,a.e+1);}
 return NormF(s,a.e);
}
NormF norm_sub_f32(float hi,float lo) {
 let e1_raw=unpack_exact(hi);
 let e2_raw=unpack_exact(lo);
 if (e2_raw.mant==0u) {return norm_f32(hi);}
 let l1=firstbithigh(e1_raw.mant);
 let m1=e1_raw.mant<<(23u-l1);
 let e1=int(e1_raw.shift)+int(l1)-149;
 let l2=firstbithigh(e2_raw.mant);
 let m2=e2_raw.mant<<(23u-l2);
 let e2=int(e2_raw.shift)+int(l2)-149;
 let d=e1-e2;
 if (d==0) {
  let diff=m1-m2;
  let ld=firstbithigh(diff);
  let mant=(diff<<(23u-ld))&0x7fffffu;
  return NormF(asfloat(0x3f800000u|mant),e1-int(23u-ld));
 }
 if (d==1) {
  let diff=(m1<<1u)-m2;
  let ld=firstbithigh(diff);
  if (ld<=23u) {
   let mant=(diff<<(23u-ld))&0x7fffffu;
   return NormF(asfloat(0x3f800000u|mant),e1-1-int(23u-ld));
  }
  return NormF(asfloat(0x3f800000u|((diff>>1u)&0x7fffffu)),e1);
 }
 let m1_f=asfloat(0x3f800000u|(m1&0x7fffffu));
 if (d>=28) {return NormF(m1_f,e1);}
 let m2_f=asfloat(0x3f800000u|(m2&0x7fffffu));
 let s=m1_f-ldexp(m2_f,-d);
 if (s<1.) {return NormF(s*2.,e1-1);}
 return NormF(s,e1);
}
float scatter_scale(float3 pivot,float3 eye) {
 let f=scatter[0].zw;
 if (f32_mag(f.y)==0u) {return 1.;}
 let sq=dist_sq_576(pivot,eye);
 uint hi_sq[18] = {};
 add_prod_576(hi_sq,f.y,f.y,0u,false);
 let sq_hi=sub_576(hi_sq,sq);
 var hi_nz=0u;
 for(var i=0u;i<SCATTER_SQ_WORDS;i++){hi_nz|=sq_hi[i];}
 if ((sq_hi[17]>>31u)!=0u || hi_nz==0u) {return 0.;}
 uint lo_sq[18] = {};
 add_prod_576(lo_sq,f.x,f.x,0u,false);
 let sq_lo=sub_576(sq,lo_sq);
 var lo_nz=0u;
 for(var i=0u;i<SCATTER_SQ_WORDS;i++){lo_nz|=sq_lo[i];}
 if ((sq_lo[17]>>31u)!=0u || lo_nz==0u) {return 1.;}
 // Strictly f.x < dist < f.y, so sq > 0. Find highest set bit of sq.
 var top_w=0u;
 for(var i=0u;i<SCATTER_SQ_WORDS;i++){
  if (sq[i]!=0u) {top_w=i;}
 }
 let bit_pos=top_w*32u+firstbithigh(sq[top_w]);
 // Choose even shift s_shift = 2 * half_shift so M = sq * 2^(-s_shift) has
 // MSB at bit 62 or 63 (2^62 <= M < 2^64).
 let even_top=bit_pos|1u;
 let half_shift=int(even_top+1u)/2-32;
 let s_shift=2*half_shift;
 // Extract 64-bit M = sq >> s_shift (or << -s_shift when s_shift < 0).
 var m=uint2(0u,0u);
 if (s_shift>=0) {
  let w=s_shift>>5;
  let b=uint(s_shift&31);
  let w0=extract_word_576(sq,w);
  let w1=extract_word_576(sq,w+1);
  let w2=extract_word_576(sq,w+2);
  if (b==0u) {
   m=uint2(w0,w1);
  }else{
   m=uint2((w0>>b)|(w1<<(32u-b)),(w1>>b)|(w2<<(32u-b)));
  }
 }else{
  let sh=uint(-s_shift);
  if (sh<32u) {
   m=uint2(sq[0]<<sh,(sq[1]<<sh)|(sq[0]>>(32u-sh)));
  }else if (sh==32u) {
   m=uint2(0u,sq[0]);
  }else{
   m=uint2(0u,sq[0]<<(sh-32u));
  }
 }
 // 32 exact bits of dist = r * 2^(half_shift - 149), MSB at bit 31.
 let r=isqrt64(m);
 let dist_nf=NormF(asfloat(0x3f800000u|((r>>8u)&0x7fffffu)),half_shift-118);
 let span_nf=norm_sub_f32(f.y,f.x);
 // Use conjugate identities dist - lo = (sq - lo^2) / (dist + lo) and
 // hi - dist = (hi^2 - sq) / (hi + dist) so narrow fades keep full precision.
 var lo_le_hi=true;
 for(var i=0u;i<SCATTER_SQ_WORDS;i++){
  let idx=SCATTER_SQ_WORDS-1u-i;
  if (sq_lo[idx]!=sq_hi[idx]) {
   lo_le_hi=sq_lo[idx]<sq_hi[idx];
   break;
  }
 }
 if (lo_le_hi) {
  let num=norm_576(sq_lo);
  let sum_nf=norm_add_pos(dist_nf,norm_f32(f.x));
  let de=num.e-sum_nf.e-span_nf.e;
  if (de<-63) {return 1.;}
  let t=clamp(ldexp(num.m/(sum_nf.m*span_nf.m),min(de,4)),0.,1.);
  return 1.-t*t*(3.-2.*t);
 }
 let num=norm_576(sq_hi);
 let sum_nf=norm_add_pos(norm_f32(f.y),dist_nf);
 let de=num.e-sum_nf.e-span_nf.e;
 if (de<-75) {return 0.;}
 let u=clamp(ldexp(num.m/(sum_nf.m*span_nf.m),min(de,4)),0.,1.);
 return u*u*(3.-2.*u);
}
