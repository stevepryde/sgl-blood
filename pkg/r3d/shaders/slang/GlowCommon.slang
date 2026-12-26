// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// GlowVertex::kind (shading/vertex.rs): a tapered profile and a line; any
// other kind is uniform.
static const uint GLOW_TAPERED=1u;
static const uint GLOW_LINE=2u;
// A glow vertex as the scene's glow buffer holds it (GlowVertex).
struct GlowVertex {
 float3 position : TEXCOORD0;
 float4 color : TEXCOORD1;
 uint kind : TEXCOORD2;
 float soft_distance : TEXCOORD3;
 float2 uv : TEXCOORD4;
 float taper : TEXCOORD5;
 float2 ripple_frequency : TEXCOORD6;
 float ripple_amplitude : TEXCOORD7;
 float3 other : TEXCOORD8;
 float offset : TEXCOORD9;
};
struct Glow {
 float4 clip : SV_Position;
 float2 uv : TEXCOORD0;
 float4 color : TEXCOORD1;
 nointerpolation uint kind : TEXCOORD2;
 float view_depth : TEXCOORD3;
 nointerpolation float soft_distance : TEXCOORD4;
 nointerpolation float taper : TEXCOORD5;
 nointerpolation float2 ripple_frequency : TEXCOORD6;
 nointerpolation float ripple_amplitude : TEXCOORD7;
};
[shader("vertex")]
Glow glow_vs(GlowVertex vertex) {
 let position=vertex.position;
 let other=vertex.other;
 Glow o = {};
 o.clip=mul(float4(position,1.), view.view_projection);
 o.uv=vertex.uv;
 o.color=vertex.color;
 o.kind=vertex.kind;
 o.soft_distance=vertex.soft_distance;
 o.taper=vertex.taper;
 o.ripple_frequency=vertex.ripple_frequency;
 o.ripple_amplitude=vertex.ripple_amplitude;
 o.view_depth=-(mul(float4(position,1.), view.view)).z;
 if (vertex.kind==GLOW_LINE) {
  var end=mul(float4(other,1.), view.view_projection);
  // Expand the visible segment. Dividing an endpoint behind the camera by a
  // clamped W changes its projected direction and skews the one-pixel strip.
  // Near plane is clip.z = clip.w; clip before the perspective division.
  let start_near=o.clip.w-o.clip.z;
  let end_near=end.w-end.z;
  if (start_near<0. && end_near<0.) {
   o.clip=float4(0.,0.,-1.,1.);
   return o;
  }
  if (start_near<0.) {
   let t=start_near/(start_near-end_near);
   o.clip=lerp(o.clip,end,t);
   o.clip.z=o.clip.w;
   let end_depth=-(mul(float4(other,1.), view.view)).z;
   o.view_depth=lerp(o.view_depth,end_depth,t);
  } else if (end_near<0.) {
   let t=end_near/(end_near-start_near);
   end=lerp(end,o.clip,t);
   end.z=end.w;
  }
  let size=max(view.viewport,float2(1.));
  let delta=(end.xy/end.w-o.clip.xy/o.clip.w)*size;
  let along=delta/max(length(delta),.00001);
  // One drawing-buffer pixel, perpendicular to the projected segment at every depth.
  o.clip=float4(o.clip.xy+float2(-along.y,along.x)*vertex.offset*2./size*o.clip.w,o.clip.zw);
 }
 return o;
}
bool mul_finite(float a,float b) {
 let ea=(asuint(a)>>23u)&0xffu;
 let eb=(asuint(b)>>23u)&0xffu;
 if (ea==0u||eb==0u||ea+eb<=380u) {
  return true;
 }
 if (ea+eb>=382u) {
  return false;
 }
 let ma=asfloat((asuint(a)&0x007fffffu)|0x3f800000u);
 let mb=asfloat((asuint(b)&0x007fffffu)|0x3f800000u);
 // Product is (ma * mb) * 2^127; finite in f32 iff ma * mb < 2.
 return ma*mb<2.;
}
float glow_alpha(Glow i) {
 var alpha=i.color.a;
 if (i.kind==GLOW_TAPERED) {
  if (i.ripple_amplitude>0.) {
   var wave=0.;
   if (mul_finite(i.uv.x,i.ripple_frequency.x)&&mul_finite(i.uv.y,i.ripple_frequency.y)) {
    let p0=i.uv.x*i.ripple_frequency.x;
    let p1=i.uv.y*i.ripple_frequency.y;
    if (((asuint(p0*.5+p1*.5)>>23u)&0xffu)<254u) {
     wave=sin(p0+p1);
    }
   }
   alpha*=clamp((1.-2.*i.ripple_amplitude)+max(1.+wave,0.)*i.ripple_amplitude,0.,1.);
  }
  // (1 - clamp(v, 0, 1))^taper with taper == 0 leaving alpha whole.
  // Small v uses the positive power series for -ln(1 - v) to avoid both
  // 1 - v cancellation and WGSL's permitted positive log2 error near 1.
  if (i.taper>0.) {
   if (i.uv.y>=1.) {
    return 0.;
   }
   if (i.uv.y>0.) {
    if (i.uv.y<.25) {
     let v=i.uv.y;
     let neg_ln=v*(1.+v*(.5+v*(1./3.+v*(.25+v*(.2+v*(1./6.+v*(1./7.+v*(.125+v*(1./9.+v*.1)))))))));
     let et=(asuint(i.taper)>>23u)&0xffu;
     let el=(asuint(neg_ln)>>23u)&0xffu;
     if (et>=1u&&el>=1u&&et+el>=262u) {
      return 0.;
     }
     let decay=clamp(exp(-(i.taper*neg_ln)*(1./3.)),0.,1.);
     alpha=((alpha*decay)*decay)*decay;
    } else {
     if (i.taper>=671.) {
      return 0.;
     }
     let decay=clamp(pow(1.-i.uv.y,i.taper*(1./3.)),0.,1.);
     alpha=((alpha*decay)*decay)*decay;
    }
   }
  }
 }
 return alpha;
}
[[vk::constant_id(0)]] const bool glow_blended = false;
float4 glow_color(Glow i) {
 let ctx=GlowContext(i.uv,i.clip.xy,i.view_depth,frame.elapsed_seconds,frame.animation_phase);
 return glow_shade(float4(i.color.rgb,glow_alpha(i)),ctx);
}
// Vertex alpha can exceed one or be negative; only additive light uses
// unbounded alpha. Depth tests bounded coverage before soft fade.
float glow_coverage(float alpha) {
 let clean=asfloat(select(finite(alpha), asuint(alpha), 0u));
 return clamp(clean,0.,1.);
}
[shader("fragment")]
void glow_depth_fs(Glow i) {
 if (glow_coverage(glow_color(i).a)<=0.) {discard;}
}

float4 glow_soft_color(Glow i) {
 let color=glow_color(i);
 let alpha=select(glow_blended, glow_coverage(color.a), color.a);
 let a=alpha*soft_fade(effect_depth,i.clip,i.view_depth,i.soft_distance);
 if (glow_blended) {
  return float4(frame_fog(color.rgb,i.clip.xy,i.view_depth)*a,a);
 }
 // The background already contains the in-scattered light (D-44).
 return float4(frame_fog_premultiplied(color.rgb,float3(0.),i.clip.xy,i.view_depth),a);
}
[shader("fragment")]
float4 glow_soft_fs(Glow i) : SV_Target0 {
 return glow_soft_color(i);
}
// The frame's exposure multiplier (stages/exposure.rs), which the tone map
// and FSR apply: the fixed exposure's, or with automatic exposure the one
// the last rendered frame adapted to, since this frame's is metered from the
// frame the glow is drawn onto.
[[vk::binding(2, 1)]] Texture2D<float4> effect_exposure;
// The temporal masks (view/targets.rs): additive glow is a reactive emitter in AMD's FSR
// sample (FidelityFX SDK 1.1.4, MIT, see LICENSE-amd-fidelityfx.txt,
// framework/rendermodules/translucency/shaders/particlerender.hlsl:249-254 and
// samples/fsrapi/fsrapirendermodule.cpp:100-101): reactivity max(r, g, b)
// times alpha, no transparency and composition. Modified: the colour is the
// glow's radiance at the frame's exposure, the light it adds to the frame
// FSR accumulates and the tone map shows (FSR multiplies its input by that
// exposure before every comparison: ffx_fsr2_common.h PrepareRgb), as the
// sample's particle colour is at its exposure of 1; and the reactivity is
// capped at 0.9, as AMD's FSR documentation recommends ("Reactive mask";
// temporal_reactive).
struct GlowMasked {
 float4 color : SV_Target0;
 float4 reactive : SV_Target1;
 float composition : SV_Target2;
};
float additive_reactive(float3 rgb,float exposure,float alpha) {
 var peak=max(rgb.r,max(rgb.g,rgb.b));
 var a=alpha;
 if (peak<0.&&a<0.) {
  peak=-peak;
  a=-a;
 }
 if (!(peak>0.&&exposure>0.&&a>0.)) {
  return 0.;
 }
 let ea=(asuint(peak)>>23u)&0xffu;
 let eb=(asuint(exposure)>>23u)&0xffu;
 let ec=(asuint(a)>>23u)&0xffu;
 if (ea>=1u&&eb>=1u&&ec>=1u&&ea+eb+ec>=382u) {
  return 1.;
 }
 let lo=min(peak,min(exposure,a));
 let hi=max(peak,max(exposure,a));
 var mid=a;
 if ((peak>=exposure&&peak<=a)||(peak>=a&&peak<=exposure)) {
  mid=peak;
 } else if ((exposure>=peak&&exposure<=a)||(exposure>=a&&exposure<=peak)) {
  mid=exposure;
 }
 let p=lo*hi;
 let ep=(asuint(p)>>23u)&0xffu;
 let em=(asuint(mid)>>23u)&0xffu;
 if (ep>=1u&&em>=1u&&ep+em>=255u) {
  return 1.;
 }
 return p*mid;
}
[shader("fragment")]
GlowMasked glow_soft_masked_fs(Glow i) {
 let color=glow_soft_color(i);
 if (glow_blended) {return GlowMasked(color,temporal_reactive(color.a),color.a);}
 let exposure=effect_exposure[int2(0)].r;
 return GlowMasked(color,temporal_reactive(additive_reactive(color.rgb,exposure,color.a)),0.);
}

[[vk::binding(1, 1)]] DepthTexture2D effect_depth;
