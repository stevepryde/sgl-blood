// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Godot ed1daf0bf001b61586d9930840f2f1394092c079 MultiMesh rows,
// servers/rendering/renderer_rd/storage_rd/mesh_storage.cpp (MIT).
// Distance fade adapted from Wicked Engine 4323a33c94d021d45404adaf863e9b01673ab365
// WickedEngine/shaders/hairparticleVS.hlsl (MIT). D-253 uses geometric scale.

struct ScatterRecord {
 float4 rows[3]; float4 shader_data;
};
// A u32-addressed chunk table needs at most 32 binary-search halvings.
static const uint SCATTER_CHUNK_SEARCH_STEPS=32u;
uint scatter_chunk(uint i) {
 var lo=0u;
 var hi=asuint(scatter[0].y);
 for(var step=0u;step<SCATTER_CHUNK_SEARCH_STEPS;step++){
  if (lo+1u>=hi) {break;}
  let mid=lo+(hi-lo)/2u;
  if (i<asuint(scatter[1u+5u*mid].w)) {hi=mid;}else{lo=mid;}
 }
 return lo;
}
ScatterRecord scatter_record(uint i) {
 let at=5u*asuint(scatter[0].y)+4u*i;
 return ScatterRecord({scatter[1u+at], scatter[1u+at+1u], scatter[1u+at+2u]},scatter[1u+at+3u]);
}
// Pure-u32 normalized 27-bit term (MSB at bit 26, value = mant * 2^(exp - 26)).
// Initial f32 values occupy bits 26..3, leaving 3 exact LSBs so up to 3 close
// opposite-sign reductions never lose a bit.
struct ScatterTerm { uint mant; int exp; bool neg; };
ScatterTerm unpack_term(float v) {
 let u=asuint(v);
 let mag=u&0x7fffffffu;
 if (mag==0u) {return ScatterTerm(0u,-10000,false);}
 let neg=(u>>31u)!=0u;
 let exp=int(mag>>23u);
 let frac=mag&0x7fffffu;
 if (exp==0) {
  let lead=firstbithigh(frac);
  return ScatterTerm(frac<<(26u-lead),int(lead)-149,neg);
 }
 return ScatterTerm((0x800000u|frac)<<3u,exp-127,neg);
}
bool term_gt(ScatterTerm a,ScatterTerm b) {
 if (a.mant==0u) {return false;}
 if (b.mant==0u) {return true;}
 if (a.exp!=b.exp) {return a.exp>b.exp;}
 return a.mant>b.mant;
}
ScatterTerm[4] sort4(ScatterTerm t[4]) {
 var a=t;
 if (term_gt(a[1],a[0])) {let tmp=a[0];a[0]=a[1];a[1]=tmp;}
 if (term_gt(a[3],a[2])) {let tmp=a[2];a[2]=a[3];a[3]=tmp;}
 if (term_gt(a[2],a[0])) {let tmp=a[0];a[0]=a[2];a[2]=tmp;}
 if (term_gt(a[3],a[1])) {let tmp=a[1];a[1]=a[3];a[3]=tmp;}
 if (term_gt(a[2],a[1])) {let tmp=a[1];a[1]=a[2];a[2]=tmp;}
 return a;
}
// Exact subtraction for |a| >= |b| > 0, opposite signs, a.exp - b.exp <= 1.
ScatterTerm sub_close(ScatterTerm a,ScatterTerm b) {
 let d=a.exp-b.exp;
 var diff=0u;
 if (d==0) {diff=a.mant-b.mant;}else{diff=(a.mant<<1u)-b.mant;}
 if (diff==0u) {return ScatterTerm(0u,-10000,false);}
 let lead=firstbithigh(diff);
 let new_exp=a.exp-select(d==0, 26, 27)+int(lead);
 var new_mant=0u;
 if (lead<=26u) {
  new_mant=diff<<(26u-lead);
 }else{
  new_mant=diff>>1u;
 }
 return ScatterTerm(new_mant,new_exp,a.neg);
}
uint2 u64_add(uint2 a,uint2 b) {
 let lo=a.x+b.x;
 return uint2(lo,a.y+b.y+select(lo<a.x, 1u, 0u));
}
uint2 u64_sub(uint2 a,uint2 b) {
 return uint2(a.x-b.x,a.y-b.y-select(a.x<b.x, 1u, 0u));
}
uint2 u64_shl(uint v,uint s) {
 if (s==0u) {return uint2(v,0u);}
 if (s<32u) {return uint2(v<<s,v>>(32u-s));}
 return uint2(0u,v<<(s-32u));
}
struct ShrRes { uint2 val; bool dropped; };
ShrRes u64_shr_low(uint v,uint s) {
 if (s>=32u) {return ShrRes(uint2(0u,0u),v!=0u);}
 let mask=(1u<<s)-1u;
 return ShrRes(uint2(v>>s,0u),(v&mask)!=0u);
}
// Round-to-nearest-even right shift of (mag, sticky) by sh >= 35.
uint u64_round_shr_hi(uint2 mag,bool sticky,uint sh) {
 if (sh>=64u) {return 0u;}
 let hk=sh-33u;
 var q=mag.y>>(sh-32u);
 let halfValue=((mag.y>>hk)&1u)!=0u;
 var below=sticky||(mag.x!=0u);
 if (hk>0u) {
  below=below||((mag.y&((1u<<hk)-1u))!=0u);
 }
 if (halfValue&&(below||((q&1u)==1u))) {q+=1u;}
 return q;
}
int unpack_tail(uint bits,uint shift) {
 let c=(bits>>shift)&3u;
 if (c==1u) {return 1;}
 if (c==2u) {return -1;}
 return 0;
}
// Exact single-rounded IEEE-754 sum RN(off + hi + lo + lo2 + eps * tail) in
// pure u32 arithmetic. Immune to WGSL reassociation, double rounding, and FTZ.
float scatter_add_tail(float off,float hi,float lo,float lo2,int tail) {
 var t=sort4({unpack_term(off), unpack_term(hi), unpack_term(lo), unpack_term(lo2)});
 // At most 3 close-exponent opposite-sign reductions eliminate all cancellation.
 for(var step=0u;step<3u;step++){
  var changed=false;
  for(var idx=0u;idx<3u;idx++){
   let a=t[idx];
   let b=t[idx+1u];
   if (a.mant!=0u && b.mant!=0u && a.neg!=b.neg && (a.exp-b.exp)<=1) {
    t[idx]=sub_close(a,b);
    t[idx+1u]=ScatterTerm(0u,-10000,false);
    t=sort4(t);
    changed=true;
    break;
   }
  }
  if (!changed) {break;}
 }
 if (t[0].mant==0u) {return 0.;}
 // Place t[0] with MSB at bit 60 (34 bits below LSB of 27-bit mantissa).
 // Since remaining opposite-sign pairs differ by >= 2 exponents and at most
 // one pair can sit near e0, bit-length of acc stays strictly in 59..=62.
 let e0=t[0].exp;
 var acc=u64_shl(t[0].mant,34u);
 let acc_neg=t[0].neg;
 var rem_sign=0;
 for(var k=1u;k<4u;k++){
  let tk=t[k];
  if (tk.mant==0u) {continue;}
  let diff_e=uint(e0-tk.exp);
  var val=uint2(0u,0u);
  var dropped=false;
  if (diff_e<=34u) {
   val=u64_shl(tk.mant,34u-diff_e);
  }else{
   let r=u64_shr_low(tk.mant,diff_e-34u);
   val=r.val;
   dropped=r.dropped;
  }
  if (tk.neg==acc_neg) {
   acc=u64_add(acc,val);
  }else{
   acc=u64_sub(acc,val);
  }
  if (dropped && rem_sign==0) {
   rem_sign=select(tk.neg, -1, 1);
  }
 }
 if (tail!=0 && rem_sign==0) {rem_sign=tail;}
 var sticky=false;
 if (rem_sign!=0) {
  if ((rem_sign<0)==acc_neg) {
   sticky=true;
  }else{
   acc=u64_sub(acc,uint2(1u,0u));
   sticky=true;
  }
 }
 if (acc.y==0u && acc.x==0u) {return 0.;}
 let bl=33u+firstbithigh(acc.y);
 var res_exp=e0-60+int(bl)-1;
 let sign_bit=select(acc_neg, 0x80000000u, 0u);
 if (res_exp<-126) {
  let sub_shift=uint(int(bl)-24+(-126-res_exp));
  let q=u64_round_shr_hi(acc,sticky,sub_shift);
  if (q==0u) {return 0.;}
  return asfloat(sign_bit|q);
 }
 var q=u64_round_shr_hi(acc,sticky,bl-24u);
 if (q>=0x1000000u) {
  q>>=1u;
  res_exp+=1;
 }
 if (res_exp>127) {return asfloat(sign_bit|0x7f7fffffu);}
 return asfloat(sign_bit|(uint(res_exp+127)<<23u)|(q&0x7fffffu));
}
float3 scatter_add_tail3(float3 off,float3 hi,float3 lo,float3 lo2,uint tail_bits) {
 return float3(
  scatter_add_tail(off.x,hi.x,lo.x,lo2.x,unpack_tail(tail_bits,0u)),
  scatter_add_tail(off.y,hi.y,lo.y,lo2.y,unpack_tail(tail_bits,2u)),
  scatter_add_tail(off.z,hi.z,lo.z,lo2.z,unpack_tail(tail_bits,4u)),
 );
}
float4x4 scatter_pose(uint i) {
 let r=scatter_record(i);
 var model=transpose(float4x4(r.rows[0],r.rows[1],r.rows[2],float4(0.,0.,0.,1.)));
 let chunk=5u*scatter_chunk(i);
 let off=float3(r.rows[0].w,r.rows[1].w,r.rows[2].w);
 model[3]=float4(scatter_add_tail3(off,scatter[1u+chunk].xyz,scatter[1u+chunk+3u].xyz,scatter[1u+chunk+4u].xyz,asuint(scatter[1u+chunk+3u].w)),1.);
 return model;
}
uint f32_mag(float x) {return asuint(x)&0x7fffffffu;}
uint f32_ord(float x) {
 let u=asuint(x);
 return select((u&0x80000000u)!=0u, ~u, u|0x80000000u);
}
float f32_clamp_exact(float x,float lo,float hi) {
 let ox=f32_ord(x);
 if (ox<f32_ord(lo)) {return lo;}
 if (ox>f32_ord(hi)) {return hi;}
 return x;
}
float f32_step_up(float x) {
 let u=asuint(x);
 if ((u&0x7fffffffu)==0u) {return asfloat(1u);}
 if ((u&0x80000000u)==0u) {
  if (u>=0x7f7fffffu) {return asfloat(0x7f7fffffu);}
  return asfloat(u+1u);
 }
 return asfloat(u-1u);
}
float f32_step_down(float x) {
 let u=asuint(x);
 if ((u&0x7fffffffu)==0u) {return asfloat(0x80000001u);}
 if ((u&0x80000000u)!=0u) {
  if ((u&0x7fffffffu)>=0x7f7fffffu) {return asfloat(0xff7fffffu);}
  return asfloat(u+1u);
 }
 return asfloat(u-1u);
}
float3 f32_step_up3(float3 v) {
 return float3(f32_step_up(v.x),f32_step_up(v.y),f32_step_up(v.z));
}
float3 f32_step_down3(float3 v) {
 return float3(f32_step_down(v.x),f32_step_down(v.y),f32_step_down(v.z));
}
// 576-bit signed fixed-point accumulator (18 u32 words, LSB = 2^-298).
// Covers every exact sum/difference of products of finite f32s with zero
// rounding, overflow, underflow, or subnormal FTZ loss.
static const uint SCATTER_SQ_WORDS=18u;

struct ExactF { uint mant; uint shift; bool neg; };
ExactF unpack_exact(float v) {
 let u=asuint(v);
 let mag=u&0x7fffffffu;
 if (mag==0u) {return ExactF(0u,0u,false);}
 let neg=(u>>31u)!=0u;
 let exp=mag>>23u;
 let frac=mag&0x7fffffu;
 if (exp==0u) {return ExactF(frac,0u,neg);}
 return ExactF(0x800000u|frac,exp-1u,neg);
}
uint2 mul24(uint a,uint b) {
 let a0=a&0xffffu;
 let a1=a>>16u;
 let b0=b&0xffffu;
 let b1=b>>16u;
 let p00=a0*b0;
 let p01=a0*b1;
 let p10=a1*b0;
 let p11=a1*b1;
 let mid=p01+p10;
 let mid_c=select(mid<p01, 1u, 0u);
 let lo=p00+(mid<<16u);
 let lo_c=select(lo<p00, 1u, 0u);
 let hi=p11+(mid>>16u)+(mid_c<<16u)+lo_c;
 return uint2(lo,hi);
}
void add_prod_576(inout uint acc[18],float a,float b,uint extra_shift,bool neg_term) {
 let ea=unpack_exact(a);
 let eb=unpack_exact(b);
 if (ea.mant==0u || eb.mant==0u) {return;}
 let neg=(ea.neg!=eb.neg)!=neg_term;
 let p=mul24(ea.mant,eb.mant);
 let sh=ea.shift+eb.shift+extra_shift;
 let w=sh>>5u;
 let bit=sh&31u;
 uint v[3]={p.x, p.y, 0u};
 if (bit!=0u) {
  v[0]=p.x<<bit;
  v[1]=(p.x>>(32u-bit))|(p.y<<bit);
  v[2]=p.y>>(32u-bit);
 }
 if (!neg) {
  var carry=0u;
  for(var j=0u;j<3u;j++){
   let idx=w+j;
   let cur=acc[idx];
   let s1=cur+v[j];
   let c1=select(s1<cur, 1u, 0u);
   let s2=s1+carry;
   let c2=select(s2<s1, 1u, 0u);
   acc[idx]=s2;
   carry=c1+c2;
  }
  for(var idx=w+3u;idx<SCATTER_SQ_WORDS;idx++){
   if (carry==0u) {break;}
   let cur=acc[idx];
   let s=cur+carry;
   carry=select(s<cur, 1u, 0u);
   acc[idx]=s;
  }
 }else{
  var borrow=0u;
  for(var j=0u;j<3u;j++){
   let idx=w+j;
   let cur=acc[idx];
   let sub=v[j]+borrow;
   let c1=select(sub<v[j], 1u, 0u);
   let b2=select(cur<sub, 1u, 0u);
   acc[idx]=cur-sub;
   borrow=c1+b2;
  }
  for(var idx=w+3u;idx<SCATTER_SQ_WORDS;idx++){
   if (borrow==0u) {break;}
   let cur=acc[idx];
   let b2=select(cur<borrow, 1u, 0u);
   acc[idx]=cur-borrow;
   borrow=b2;
  }
 }
}
uint[18] dist_sq_576(float3 a,float3 b) {
 uint acc[18] = {};
 add_prod_576(acc,a.x,a.x,0u,false);
 add_prod_576(acc,b.x,b.x,0u,false);
 add_prod_576(acc,a.x,b.x,1u,true);
 add_prod_576(acc,a.y,a.y,0u,false);
 add_prod_576(acc,b.y,b.y,0u,false);
 add_prod_576(acc,a.y,b.y,1u,true);
 add_prod_576(acc,a.z,a.z,0u,false);
 add_prod_576(acc,b.z,b.z,0u,false);
 add_prod_576(acc,a.z,b.z,1u,true);
 return acc;
}
// Returns -1 if sq < bound^2, 0 if equal, +1 if sq > bound^2.
int cmp_sq_576(uint sq[18],float bound) {
 var d=sq;
 add_prod_576(d,bound,bound,0u,true);
 if ((d[17]>>31u)!=0u) {return -1;}
 var nz=0u;
 for(var i=0u;i<SCATTER_SQ_WORDS;i++){nz|=d[i];}
 return select(nz!=0u, 1, 0);
}
bool scatter_distance_cmp(float3 a,float3 b,float bound,bool strict) {
 let c=cmp_sq_576(dist_sq_576(a,b),bound);
 return select(strict, c>0, c>=0);
}
