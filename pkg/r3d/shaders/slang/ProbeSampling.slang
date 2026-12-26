// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Dimensions.slang"
// Baked specular probe layout (scene/probes.rs), shared by every
// shader that binds a collection.
// Three.js 0.185.1 PMREMUtils / PMREMNode. PMREMGenerator output is retained
// verbatim in layer zero.
float3 pmrem_direction(float3 direction,float rotation) {
 let c=cos(rotation);
 let s=sin(rotation);
 return float3(c*direction.x-s*direction.z,-direction.y,s*direction.x+c*direction.z);
}
float pmrem_mip(float rough) {
 if (rough>=.8) {
  return (1.-rough)/.2-2.;
 }
 if (rough>=.4) {
  return (.8-rough)*3./.4-1.;
 }
 if (rough>=.305) {
  return (.4-rough)/.095+2.;
 }
 if (rough>=.21) {
  return (.305-rough)/.095+3.;
 }
 return -2.*log2(1.16*max(rough,0.00000001));
}
float3 pmrem_bilinear(Texture2DArray<float4> map,SamplerState filtering,float3 d,float mip_level) {
 let a=abs(d);
 var face=0.;
 var uv=float2(0.);
 if (a.x>a.z) {
  if (a.x>a.y) {
   face=select(d.x>0., 0., 3.);
  } else {
   face=select(d.y>0., 1., 4.);
  }
 } else {
  if (a.z>a.y) {
   face=select(d.z>0., 2., 5.);
  } else {
   face=select(d.y>0., 1., 4.);
  }
 }
 if (face==0.) {
  uv=float2(d.z,d.y)/a.x;
 } else if (face==1.) {
  uv=float2(-d.x,-d.z)/a.y;
 } else if (face==2.) {
  uv=float2(-d.x,d.y)/a.z;
 } else if (face==3.) {
  uv=float2(-d.z,d.y)/a.x;
 } else if (face==4.) {
  uv=float2(-d.x,d.z)/a.y;
 } else {
  uv=float2(d.x,d.y)/a.z;
 }
 let size=float2(textureDimensions(map));
 let max_face=size.y*.25;
 let filter_mip=max(4.-mip_level,0.);
 let face_size=exp2(max(mip_level,4.));
 uv=(uv*.5+float2(.5))*(face_size-2.)+float2(1.);
 if (face>2.) {
  uv.y+=face_size;
  face-=3.;
 }
 uv.x+=face*face_size+filter_mip*48.;
 uv.y+=4.*(max_face-face_size);
 return map.SampleLevel(filtering, float3(uv/size,0.), 0.).rgb;
}
float3 pmrem_sample(Texture2DArray<float4> map,SamplerState filtering,float3 direction,float rough) {
 let max_mip=log2(float(textureDimensions(map).y)) - 2.;
 let mip=clamp(pmrem_mip(rough),-2.,max_mip);
 let whole=floor(mip);
 let fraction=frac(mip);
 let low=pmrem_bilinear(map,filtering,direction,whole);
 if (fraction==0.) {
  return low;
 }
 return lerp(low,pmrem_bilinear(map,filtering,direction,whole+1.),fraction);
}
