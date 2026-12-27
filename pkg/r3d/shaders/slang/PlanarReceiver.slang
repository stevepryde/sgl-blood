// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "PlanarReflections.slang"

// Water2 (three.js r187, MIT) hides its surface from its reflection and
// divides light at the interface. Here the ordinary blended BRDF already
// does the latter. Return incident radiance only, with no second Fresnel.
[[vk::binding(8, 0)]] DepthTexture2D surface_depth;
[[vk::binding(9, 0)]] Texture2D<float4> receivers;

struct ShorelineSample {
 float4 light;
 float weight;
};
// A relaxed near plane admits walls down to the lowest trough. Test each
// bilinear contributor against the actual receiver height before filtering.
// A rejected sample means missing coverage, not black reflected light.
ShorelineSample shoreline(float2 uv,float3 world) {
 let size=float2(textureDimensions(planar_picture_depth));
 let pos=uv*size-.5;
 let base=int2(floor(pos));
 let f=frac(pos);
 var sum=float4(0.);
 var footprint=0.;
 // Four corners of exactly one bilinear footprint.
 const uint CORNERS=4u;
 for(var i=0u;i<CORNERS;i++) {
  let offset=uint2(i&1u,i>>1u);
  let p=base+int2(offset);
  if (any(p<int2(0)) || any(p>=int2(size))) {continue;}
  let weight=select(offset==uint2(1), f, 1.-f);
  footprint+=weight.x*weight.y;
  let z=planar_picture_depth[p];
  if (z>0.) {
   let ndc=(float2(p)+.5)/size*float2(2.,-2.)+float2(-1.,1.);
   let hit=mul(float4(ndc,z,1.),planar.world_from_picture);
   if (dot(hit.xyz-world*hit.w,planar.plane.xyz)<0.) {continue;}
  }
  sum+=float4(max(planar_picture[p].rgb,float3(0.)),1.)*(weight.x*weight.y);
 }
 // Only geometry outside the texture is absent from the footprint.
 // Rejected submerged light still leaves its share for fallback.
 return ShorelineSample(sum,footprint);
}

float4 receiver_picture(float4 position) {
 let p=int2(position.xy);
 let d=surface_depth[p];
 let size=float2(textureDimensions(surface_depth));
 let ndc=position.xy/size*float2(2.,-2.)+float2(-1.,1.);
 let pointValue=mul(float4(ndc,d,1.),planar.world_from_clip);
 let world=pointValue.xyz/pointValue.w;
 if (!gbuffer_under_receiver(d,planar_depth[p])) {
  // An opaque surface sharing this plane. The strict receiver test
  // leaves an exactly coplanar blocker in front.
  if (planar.opaque==0u) {return float4(0.);}
  let m=gbuffer_material(planar_material[p]);
  return planar_radiance(world,gbuffer_reflection_normal(planar_normal[p],m.coat));
 }
 let lobe=gbuffer_receiver_lobe(receivers[p]);
 // A packed tangent frame can turn a flat normal by up to 0.01 degrees
 // (Vertex encoding). At the screen edge even that encoding error would
 // fade a lookup that should stay at its own texel.
 let flat=distance(lobe.normal,planar.plane.xyz)<=radians(.01);
 let lookup=planar_lookup(world,select(flat, planar.plane.xyz, lobe.normal));
 if (lookup.z<=0.) {return float4(0.);}
 let center=shoreline(lookup.xy,world);
 if (center.weight<=0.) {return float4(0.);}
 let base=center.light/center.weight;
 // Project the GGX half-width (slope alpha, twice the angle
 // after reflection) through the cropped reflected projection. The
 // material floor is the sharp case. Integrate a separable tent at
 // its centre and the four axial neighbours, no mip chain or history.
 let alpha=max(0.,lobe.roughness*lobe.roughness-PBR_MIN_PERCEPTUAL_ROUGHNESS*PBR_MIN_PERCEPTUAL_ROUGHNESS);
 let rows=transpose(planar.picture_from_world);
 let radius=alpha*float2(length(rows[0].xyz),length(rows[1].xyz));
 let texels=radius*float2(textureDimensions(planar_picture));
 let spread=smoothstep(.5,1.,max(texels.x,texels.y));
 if (spread==0.) {
  return base*lookup.z;
 }
 let x=float2(radius.x,0.);
 let y=float2(0.,radius.y);
 let s0=shoreline(lookup.xy-x,world);
 let s1=shoreline(lookup.xy+x,world);
 let s2=shoreline(lookup.xy-y,world);
 let s3=shoreline(lookup.xy+y,world);
 let edge_weight=s0.weight+s1.weight+s2.weight+s3.weight;
 if (edge_weight<=0.) {
  return base*lookup.z;
 }
 let edges=(s0.light+s1.light+s2.light+s3.light)/edge_weight;
 return lerp(base,edges,spread*.5)*lookup.z;
}

// Strip transmitting marks that matched a coplanar opaque surface rather
// than winning the strictly nearer receiver pass.
[shader("fragment")]
float receiver_mask_clear_fs(float4 position : SV_Position) : SV_Target0 {
 let p=int2(position.xy);
 if (gbuffer_under_receiver(surface_depth[p],planar_depth[p])) {discard;}
 return 0.;
}

[shader("fragment")]
float4 receiver_planar_fs(float4 position : SV_Position) : SV_Target0 {
 if (planar_coverage_place(planar_coverage,int2(position.xy))!=planar.place) {discard;}
 return receiver_picture(position);
}

struct ScreenPicture {
 float4 light : SV_Target0;
 float covered : SV_Target1;
};
// Only with SSR: expose misses to its normal trace, before it runs.
// The first draw initializes the mask for all other reflectors. Each
// subsequent draw replaces its own place alone.
[shader("fragment")]
ScreenPicture receiver_screen_fs(float4 position : SV_Position) {
 let p=int2(position.xy);
 let place=planar_coverage_place(planar_coverage,p);
 if (place!=planar.place) {
  if (planar.first==0u) {discard;}
  return ScreenPicture(float4(0.),float(place)/255.);
 }
 let light=receiver_picture(position);
 // A fully covered footprint can sum to just below one. Classify in
 // the same binary16 precision that stores its confidence.
#ifdef SGL_NATIVE_SPIRV
 let covered=unpackHalf2(packHalf2(light.aa)).x>=1. || !gbuffer_under_receiver(surface_depth[p],planar_depth[p]);
#else
 let covered=f16tof32(f32tof16(light.a))>=1. || !gbuffer_under_receiver(surface_depth[p],planar_depth[p]);
#endif
 return ScreenPicture(light,select(covered, float(place)/255., 0.));
}

// The destination is the screen method's premultiplied RGBA. Scale
// all four channels together before the picture goes over it, even at
// a total picture miss. Ordinary receivers fade in forward shading.
[shader("fragment")]
float4 receiver_fade_fs(float4 position : SV_Position) : SV_Target0 {
 let p=int2(position.xy);
 if (planar_coverage_place(planar_coverage,p)==0u ||
    !gbuffer_under_receiver(surface_depth[p],planar_depth[p])) {discard;}
 let roughness=gbuffer_receiver_lobe(receivers[p]).roughness;
 return float4(specular_trace_fade(roughness,planar.trace.x,planar.trace.y));
}

[[vk::binding(10, 0)]] Texture2D<float4> filtered;
[shader("fragment")]
float4 receiver_over_fs(float4 position : SV_Position) : SV_Target0 {
 let light=filtered[int2(position.xy)];
 if (light.a<=0.) {discard;}
 return light;
}
