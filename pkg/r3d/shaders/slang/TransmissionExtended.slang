// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The transmission provider of the Extended binding tier: the frame behind
// a transmissive surface from the transparent stage's mipmapped copy of the
// composed frame (bind_blended_extended.wgsl), where the draw's group 3
// holds it (BlendedTrace.transmission), filtered through lit group 0's
// trilinear clamp-to-edge sampler (decal_sampler), and the view depth of
// the opaque surface it holds at a UV, from the opaque depth the group
// binds beside it; and, as the provider of
// the blended group 3's other Extended binding a geometry pass reads, the
// exit layer at a texel, which the second exit layer's pass peels behind
// (volume_second_exit_fs in geometry.wgsl). A program composes it or
// transmission_basic.wgsl, exactly one; transmission.wgsl calls it.
//
// Mipped bicubic texture filtering by N8 (https://www.shadertoy.com/view/Dl2SDW)
// as three.js r185 ports it, textureBicubicLevel and its weights
// (src/nodes/accessors/TextureBicubic.js 6-75; commit 2431a09f, MIT,
// ../../LICENSE-three.txt), translated to Slang via WGSL, its helpers
// prefixed. Changed: each level read is clamped to the copy's last, where
// three.js reads the size of a level past it; and a level of detail that
// is one level's reads that level once, where three.js filters it twice
// and mixes the two equal results (D-116).

// Whether the copy holds this frame's composed frame.
bool transmission_frame_held() {
 return blended_trace.transmission!=0u;
}
// The copy's size in texels, at level 0.
float2 transmission_frame_size() {
 return float2(textureDimensions(blended_transmission,0));
}
float bicubic_w0(float a) {
 return (1./6.)*(a*(a*(-a+3.)-3.)+1.);
}
float bicubic_w1(float a) {
 return (1./6.)*(a*(a*(3.*a-6.))+4.);
}
float bicubic_w2(float a) {
 return (1./6.)*(a*(a*(-3.*a+3.)+3.)+1.);
}
float bicubic_w3(float a) {
 return (1./6.)*(a*a*a);
}
// g0 and g1 are the two amplitude functions.
float bicubic_g0(float a) {
 return bicubic_w0(a)+bicubic_w1(a);
}
float bicubic_g1(float a) {
 return bicubic_w2(a)+bicubic_w3(a);
}
// h0 and h1 are the two offset functions.
float bicubic_h0(float a) {
 return -1.+bicubic_w1(a)/(bicubic_w0(a)+bicubic_w1(a));
}
float bicubic_h1(float a) {
 return 1.+bicubic_w3(a)/(bicubic_w2(a)+bicubic_w3(a));
}
// The copy at `uv` and level `lod`, of whose size `texelSize` holds the
// reciprocal in xy and the texels in zw: four bilinear taps.
float4 bicubic(float2 uv,float4 texelSize,float lod) {
 let uvScaled=uv*texelSize.zw+.5;
 let iuv=floor(uvScaled);
 let fuv=frac(uvScaled);
 let g0x=bicubic_g0(fuv.x);
 let g1x=bicubic_g1(fuv.x);
 let h0x=bicubic_h0(fuv.x);
 let h1x=bicubic_h1(fuv.x);
 let h0y=bicubic_h0(fuv.y);
 let h1y=bicubic_h1(fuv.y);
 let p0=(float2(iuv.x+h0x,iuv.y+h0y)-.5)*texelSize.xy;
 let p1=(float2(iuv.x+h1x,iuv.y+h0y)-.5)*texelSize.xy;
 let p2=(float2(iuv.x+h0x,iuv.y+h1y)-.5)*texelSize.xy;
 let p3=(float2(iuv.x+h1x,iuv.y+h1y)-.5)*texelSize.xy;
 let a=bicubic_g0(fuv.y)*(g0x*blended_transmission.SampleLevel(decal_sampler, p0, lod)+g1x*blended_transmission.SampleLevel(decal_sampler, p1, lod));
 let b=bicubic_g1(fuv.y)*(g0x*blended_transmission.SampleLevel(decal_sampler, p2, lod)+g1x*blended_transmission.SampleLevel(decal_sampler, p3, lod));
 return a+b;
}
// Probe corners and edge midpoints of the bicubic support. Colour mips
// include foreground light even when the exit texel itself is clear.
bool transmission_perimeter_clear(float2 uv,float2 radius,float cutoff) {
 let lo=saturate(uv-radius);
 let hi=saturate(uv+radius);
 return transmission_frame_depth(lo)>=cutoff &&
        transmission_frame_depth(float2(hi.x,lo.y))>=cutoff &&
        transmission_frame_depth(float2(lo.x,hi.y))>=cutoff &&
        transmission_frame_depth(hi)>=cutoff &&
        transmission_frame_depth(float2(lo.x,uv.y))>=cutoff &&
        transmission_frame_depth(float2(hi.x,uv.y))>=cutoff &&
        transmission_frame_depth(float2(uv.x,lo.y))>=cutoff &&
        transmission_frame_depth(float2(uv.x,hi.y))>=cutoff;
}
// At a silhouette, reconstruct from only the visible bilinear neighbours.
// The fragment itself already passed the opaque depth test.
float4 transmission_masked(float2 uv,float2 size,float cutoff,float2 fragCoord) {
 let p=uv*size-.5;
 let base=int2(floor(p));
 let f=frac(p);
 let last=int2(size)-int2(1);
 var color=float4(0.);
 var weight=0.;
 for (var i=0;i<4;i++) {
  let offset=int2(i%2,i/2);
  let t=clamp(base+offset,int2(0),last);
  if (transmission_frame_depth((float2(t)+.5)/size)>=cutoff) {
   let w=select(offset.x==0,1.-f.x,f.x)*select(offset.y==0,1.-f.y,f.y);
   color+=w*blended_transmission.Load(int3(t,0));
   weight+=w;
  }
 }
 if (weight>0.) { return color/weight; }
 let fragTexel=clamp(int2(fragCoord*size),int2(0),last);
 return blended_transmission.Load(int3(fragTexel,0));
}
// The copy at `uv`, filtered bicubically at level `lod` (three.js's
// textureBicubicLevel): the two levels about it, each bicubic, mixed; one
// level alone where `lod` is whole (0 at an IOR of 1, which blurs nothing
// whatever the roughness) or at or past the copy's last (full roughness),
// where the two are one and their mix is either.
float4 transmission_frame_sample(float2 uv,float lod,float viewDepth,float2 fragCoord) {
 let last=float(textureNumLevels(blended_transmission)-1u);
 let fine=min(floor(lod),last);
 let coarse=min(ceil(lod),last);
 let cutoff=viewDepth*(1.-TRANSMISSION_FOREGROUND);
 let size=float2(textureDimensions(blended_scene_depth));
 let inv_size=1./size;
 if (!transmission_perimeter_clear(uv,(2.*exp2(coarse))*inv_size,cutoff)) {
  for (var level=int(coarse)-1;level>=0;level--) {
   if (transmission_perimeter_clear(uv,(2.*exp2(float(level)))*inv_size,cutoff)) {
    let mSize=float2(textureDimensions(blended_transmission,uint(level)));
    return bicubic(uv,float4(1./mSize,mSize),float(level));
   }
  }
  return transmission_masked(uv,size,cutoff,fragCoord);
 }
 let fLodSize=float2(textureDimensions(blended_transmission,uint(fine)));
 let fSample=bicubic(uv,float4(1./fLodSize,fLodSize),fine);
 if (fine==coarse) {
  return fSample;
 }
 let cLodSize=float2(textureDimensions(blended_transmission,uint(coarse)));
 let cSample=bicubic(uv,float4(1./cLodSize,cLodSize),coarse);
 return lerp(fSample,cSample,frac(lod));
}
// The linear view depth in metres of the opaque surface the copy holds at
// `uv`, SCENE_DEPTH_FAR at the sky: the opaque depth (blended_scene_depth),
// which is the copy's own, the composed frame before any blended draw, at
// the texel `uv` lies in, under the view's projection (view_depth.wgsl),
// its jitter removed as raster added it. Reads `view`.
float transmission_frame_depth(float2 uv) {
 let size=int2(textureDimensions(blended_scene_depth));
 let texel=clamp(int2(floor(uv*float2(size))),int2(0),size-int2(1));
 let ndc=float2(uv.x*2.-1.,1.-uv.y*2.)-2.*view.jitter;
 return projected_view_depth(view.projection,blended_scene_depth[texel],view_oblique_depth(view.projection,ndc));
}
float4 receiver_bounce(int2 p) {
 uint w,h;
 blended_bounce.GetDimensions(w,h);
 if (w>1u) { return blended_bounce[p/2]; }
 return float4(-1.);
}
// The exit volume layer's device depth at `texel`, which the second exit
// layer's pass (stages/transparent/volumes.rs) binds.
float volume_exit_layer(int2 texel) {
 return blended_volume_exit[texel];
}
