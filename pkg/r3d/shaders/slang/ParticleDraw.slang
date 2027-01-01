// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "FogParameters.slang"
#include <sgl/dimensions.slang>
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "BindUnlit.slang"
#include "SoftFade.slang"
#ifdef SGL_WET
#include "Pbr.slang"
#include <sgl/color_space.slang>
#include "WaterOptics.slang"
#include "WaterFog.slang"
#else
#include "FrameFog.slang"
#endif
#include "TemporalMasks.slang"
#include "Sprite.slang"
#include "Particles.slang"

// D-238. Sprite UVs, fog and coverage masks follow sprites.wgsl.
// Only image entry points use a texture or sampler.
[[vk::binding(0, 2)]] ConstantBuffer<ParticleParams> sparks;
[[vk::binding(1, 2)]] StructuredBuffer<uint4> live;
[[vk::binding(2, 2)]] StructuredBuffer<uint> visible;
[[vk::binding(3, 2)]] Texture2D<float4> particle_image;
[[vk::binding(4, 2)]] SamplerState particle_sampler;
[[vk::constant_id(0)]] const bool particle_blended = false;

struct ParticleFragment {
 float4 clip : SV_Position;
 float2 uv : TEXCOORD0;
 float4 color : TEXCOORD1;
 float view_depth : TEXCOORD2;
 nointerpolation float soft_distance : TEXCOORD3;
};

[[vk::binding(5, 2)]] ConstantBuffer<ParticleAppearance> appearance;

ParticleFragment place_particle(Particle p,float t,float2 corner,float2 uv,float3 rgb) {
 var alpha=sparks.color.a;
 if (sparks.fade_in>0.) {
  alpha*=smoothstep(0.,sparks.fade_in,t);
 }
 if (sparks.fade_out>0.) {
  alpha*=smoothstep(0.,sparks.fade_out,1.-t);
 }
 let center=sparks.origin+p.position;
 let axes=sprite_axes(view.view,float3(0.));
 let size=sparks.size*lerp(sparks.size_scale.x,sparks.size_scale.y,t)*p.size_factor;
 let position=center+size*(axes.right*corner.x+axes.up*corner.y);
 ParticleFragment o = {};
 o.clip=mul(float4(position,1.), view.view_projection);
 o.uv=uv;
 o.color=float4(rgb,alpha);
 o.soft_distance=sparks.soft_distance;
 o.view_depth=-(mul(float4(position,1.), view.view)).z;
 return o;
}

[shader("vertex")]
ParticleFragment particle_vs(uint vertex : SV_VertexID,uint instance : SV_VulkanInstanceID) {
 let p=readParticle(visible[instance]);
 let t=clamp(p.age/sparks.lifetime,0.,1.);
 let corner=sprite_quad_corner(vertex);
 return place_particle(p,t,corner,corner_uv(corner),sparks.color.rgb*asfloat(p.appearance));
}

uint flipbook_cell(float t,uint count) {
 // Compute floor(t * count) from IEEE-754 bits so grids above 2^24
 // cells stay exact and WGSL's finite-math rules cannot bypass guards.
 let bits=asuint(t);
 if (count<=1u||(bits&0x80000000u)!=0u||(bits&0x7fffffffu)>0x7f800000u) {
  return 0u;
 }
 let exp=(bits>>23u)&0xffu;
 if (exp>=127u) {
  return count-1u;
 }
 if (exp<95u) {
  return 0u;
 }
 let m=(bits&0x7fffffu)|0x800000u;
 let shift=150u-exp;
 let c_lo=count&0xffffu;
 let c_hi=count>>16u;
 let m_lo=m&0xffffu;
 let m_hi=m>>16u;
 let p0=c_lo*m_lo;
 let p1=c_lo*m_hi;
 let p2=c_hi*m_lo;
 let p3=c_hi*m_hi;
 let mid=(p0>>16u)+(p1&0xffffu)+(p2&0xffffu);
 let prod_lo=(p0&0xffffu)|((mid&0xffffu)<<16u);
 let prod_hi=(mid>>16u)+(p1>>16u)+(p2>>16u)+p3;
 if (shift>=32u) {
  return min(prod_hi>>(shift-32u),count-1u);
 }
 return min((prod_hi<<(32u-shift))|(prod_lo>>shift),count-1u);
}

ParticleFragment animated_particle(Particle p,uint vertex,uint2 dimensions) {
 let t=clamp(p.age/sparks.lifetime,0.,1.);
 let corner=sprite_quad_corner(vertex);
 var uv=corner_uv(corner);
 let word=particle_words(p.appearance);
 let brightness=particle_brightness(p.appearance,sparks.brightness_jitter);
 let angle=appearance.rotation+variation(word+0x40000000u)*appearance.rotation_jitter;
 let spin=appearance.angular_velocity+variation(word+0x80000000u)*appearance.angular_velocity_jitter;
 if (appearance.atlas_mode!=0u) {
  let grid=uint2(appearance.columns,appearance.rows);
  let count=grid.x*grid.y;
  var cell=flipbook_cell(t,count);
  if (appearance.atlas_mode==RANDOM_CELL) {
   cell=particle_random(word+0xc0000000u)%count;
  }
  let origin=uint2(cell%grid.x,cell/grid.x);
  // Both factors are at most the device texture limit (16384 on the
  // largest supported grid). Keep products exact past f32's 24 bits.
  let first=origin*dimensions/grid;
  let end=(origin+1u)*dimensions/grid;
  let low=(float2(first)+.5)/float2(dimensions);
  let high=(float2(end-1u)+.5)/float2(dimensions);
  uv=lerp(low,high,uv);
 }
 let rgb=lerp(sparks.color.rgb,appearance.color_end,t)*brightness;
 return place_particle(p,t,rotate_corner(corner,angle+spin*p.age),uv,rgb);
}

[shader("vertex")]
ParticleFragment particle_image_vs(uint vertex : SV_VertexID,uint instance : SV_VulkanInstanceID) {
 return animated_particle(readParticle(visible[instance]),vertex,textureDimensions(particle_image));
}
[shader("vertex")]
ParticleFragment particle_orb_vs(uint vertex : SV_VertexID,uint instance : SV_VulkanInstanceID) {
 return animated_particle(readParticle(visible[instance]),vertex,uint2(1u));
}

float4 orb(ParticleFragment i) {
 let offset=i.uv*2.-1.;
 // Compact quadratic kernel in squared radius. The value and slope
 // both reach zero at the circle, including every corner of the quad.
 let core=max(0.,1.-dot(offset,offset));
 return float4(i.color.rgb,i.color.a*core*core);
}
float4 particle_texel(ParticleFragment i) {
 return particle_image.Sample(particle_sampler, i.uv)*i.color;
}
float4 shade_particle(ParticleFragment i,float4 texel) {
 let a=texel.a*soft_fade(effect_depth,i.clip,i.view_depth,i.soft_distance);
 if (particle_blended) {
  return float4(frame_fog(texel.rgb,i.clip.xy,i.view_depth)*a,a);
 }
 return float4(frame_fog_premultiplied(texel.rgb,float3(0.),i.clip.xy,i.view_depth),a);
}
struct ParticleMasked {
 float4 color : SV_Target0;
 float4 reactive : SV_Target1;
 float composition : SV_Target2;
};
ParticleMasked particle_masks(float4 color) {
 return ParticleMasked(color,temporal_reactive(color.a),color.a);
}
[shader("fragment")]
float4 orb_fs(ParticleFragment i) : SV_Target0 {
 return shade_particle(i,orb(i));
}
[shader("fragment")]
ParticleMasked orb_masked_fs(ParticleFragment i) {
 return particle_masks(shade_particle(i,orb(i)));
}
[shader("fragment")]
void orb_depth_fs(ParticleFragment i) {
 if (orb(i).a<=0.) {discard;}
}
[shader("fragment")]
float4 image_fs(ParticleFragment i) : SV_Target0 {
 return shade_particle(i,particle_texel(i));
}
[shader("fragment")]
ParticleMasked image_masked_fs(ParticleFragment i) {
 return particle_masks(shade_particle(i,particle_texel(i)));
}
[shader("fragment")]
void image_depth_fs(ParticleFragment i) {
 if (particle_texel(i).a<=0.) {discard;}
}

[[vk::binding(1, 1)]] DepthTexture2D effect_depth;
