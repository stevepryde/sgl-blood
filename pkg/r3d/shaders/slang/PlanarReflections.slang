// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Dimensions.slang"
#include "ReflectionGbuffer.slang"
#include "PlanarCoverage.slang"
#include "Fullscreen.slang"
#include "FullscreenVs.slang"

// Planar reflections (stages/reflections/planar.rs; the architecture's
// Reflections): where the surface at a pixel is a planar reflector's, its
// traced lobe's reflected radiance is the reflector's picture, the scene as
// the view's mirrored camera rendered it this frame, in the form every
// method returns (premultiplied radiance, confidence): confidence 1 where
// the surface's reflected ray stays in the picture, falling to 0 where it
// leaves it. Composition takes it by the one formula (specular_lobes.wgsl).
// Vertex entry fullscreen_vs.
struct PlanarParameters {
 // The viewer's raster clip space, with its device depth, to world.
 float4x4 world_from_clip;
 // World to the picture's clip space: the reflected view's unclipped
 // projection times its view, whose x, y and w place a point in the picture.
 float4x4 picture_from_world;
 // The picture's clip space, with its device depth, to world.
 float4x4 world_from_picture;
 // The reflector's plane (unit normal, d), positive on the reflecting side.
 float4 plane;
 // The viewer's eye.
 float3 eye;
 uint opaque;
 // The width, as a share of each of the picture's sides, of the border a
 // lookup fades across (view::reflected_camera::Crop).
 float2 fade;
 // The reflector's place in the coverage mask.
 uint place;
 uint first;
 float2 trace;
};
[[vk::binding(0, 0)]] ConstantBuffer<PlanarParameters> planar;
// The planar coverage mask (planar_coverage.wgsl): the reflector's place
// where its surface is nearest, including a transmitting receiver.
[[vk::binding(1, 0)]] Texture2D<float4> planar_coverage;
[[vk::binding(2, 0)]] DepthTexture2D planar_depth;
[[vk::binding(3, 0)]] Texture2D<float4> planar_normal;
[[vk::binding(4, 0)]] Texture2D<float4> planar_material;
[[vk::binding(5, 0)]] Texture2D<float4> planar_picture;
[[vk::binding(6, 0)]] DepthTexture2D planar_picture_depth;
[[vk::binding(7, 0)]] SamplerState planar_sampler;

// Where `clip`, in the picture's clip space, lies in the picture, with its
// clip w, positive in front of the reflected camera.
float3 planar_uv(float4 clip) {
 return float3(clip.xy/clip.w*float2(.5,-.5)+float2(.5),clip.w);
}
// How far inside the picture `uv` lies: 1 in its interior, falling smoothly
// to 0 at its edges over `planar.fade` of each side, 0 outside it.
float planar_inside(float2 uv) {
 let edge=smoothstep(float2(0.),planar.fade,min(uv,float2(1.)-uv));
 return edge.x*edge.y;
}
// The confidence in the picture read at `uv` for a surface point whose own
// texel is at `own`: 1 where the lookup stays at its own texel or inside
// the picture's border, falling smoothly to 0 as it nears the picture's
// edge, which no texel lies beyond, so the border's texels are never
// stretched over what the picture does not hold and composition fills the
// rest from the surface's fallback (D-128). It is measured against the
// point's own place in the border: a reflector that runs off the screen's
// edge, where its picture has no guard band, keeps its picture whole to the
// edge wherever its reflected ray stays at its own texel. The fade is the
// screen-edge fade of a screen-space method (Godot ed1daf0's
// `margin_blend`, a smoothstep over its margin; velvet's trace), over the
// picture's own border.
float planar_confidence(float2 own,float2 uv) {
 // Both axes fade at a corner. Even a tiny positive product is the
 // full reference weight for a lookup that stays at its own texel.
 let reference=planar_inside(own);
 let inside=planar_inside(uv);
 if (reference==0.) {return sign(inside);}
 return saturate(inside/reference);
}
// Reciprocal clip W is affine over projected triangles. Estimate it
// across the reflected lobe so a depth edge cannot make the entire
// footprint switch size in a single pixel. Unfiltered pictures and
// transmitting receivers read their original depth buffer.
float planar_hit(float2 uv,float2 dx,float2 dy) {
 if (any(dx!=float2(0.)) || any(dy!=float2(0.))) {
  uint width,height,levels;
  planar_picture.GetDimensions(0,width,height,levels);
  if (levels>1u) { return planar_picture.SampleGrad(planar_sampler,uv,dx,dy).a; }
 }
 let size=float2(textureDimensions(planar_picture_depth));
 let p=clamp(int2(uv*size),int2(0),int2(size)-int2(1));
 let depth=planar_picture_depth[p];
 // The oblique projection makes the mapping depend on the texel centre.
 let ndc=(float2(p)+.5)/size*float2(2.,-2.)+float2(-1.,1.);
 let hit=mul(float4(ndc,depth,1.),planar.world_from_picture);
 return select(depth>0.,max(0.,hit.w),0.);
}

// A point on the mirror reads its own texel. A mapped normal steers
// the reflected leg, bending the image less for nearby hits (D-77).
// Return UV, confidence and the leg's length per unit of projected W.
float4 planar_lookup(float3 world,float3 normal,float2 dx,float2 dy) {
 let clip=mul(float4(world,1.),planar.picture_from_world);
 let own=planar_uv(clip);
 // A flat normal first passes through the packed vertex frame
 // (0.01 degrees), then the G-buffer. Each signed octahedral
 // component has at most half a binary16 ULP of error. Unfolding
 // adds at most both errors on the third axis, then normalizing
 // scales the error by the unit normal's L1 norm.
 let e=min(abs(octahedral_encode(normal)),float2(.5))/2048.;
 let packing=length(float3(e,e.x+e.y))*dot(abs(normal),float3(1.));
 let flat=distance(normal,planar.plane.xyz)<=radians(.01)+packing;
 var direction=reflect(normalize(world-planar.eye),select(flat, planar.plane.xyz, normal));
 let away=dot(direction,planar.plane.xyz);
 if (away<0.) { direction-=2.*away*planar.plane.xyz; }
 // W_surface / W_hit is the fraction of the virtual eye's path before
 // reflection. Scale both terms of the projection by it, keeping the
 // same finite expression at contact (1) and for sky at infinity (0).
 let ratio=saturate(clip.w*planar_hit(own.xy,dx,dy));
 let eye=planar.eye-2.*dot(float4(planar.eye,1.),planar.plane)*planar.plane.xyz;
 let leg=distance(eye,world)*(1.-ratio);
 let aim=clip*ratio+mul(float4(direction,0.),planar.picture_from_world)*leg;
 if (aim.w<=0.) { return float4(0.); }
 let uv=planar_uv(aim).xy;
 return float4(uv,planar_confidence(own.xy,uv),leg/aim.w);
}
// Derivative of uv = clip.xy / clip.w * (.5,-.5) + .5 for
// a change in reflected direction. The perspective divide includes
// the eye-to-surface distance, but only the reflected leg spreads.
// With sky at infinity the same ratio tends to 1 / direction_clip.w.
float2 planar_gradient(float3 delta,float4 lookup) {
 let d=mul(float4(delta,0.),planar.picture_from_world);
 return lookup.w*(d.xy*float2(1.,-1.)-(2.*lookup.xy-1.)*d.w);
}

float4 planar_radiance(float3 world,float3 normal,float roughness) {
 // An isotropic GGX distribution of normal slopes projects to an
 // ellipse at grazing incidence. Differentiate R=2(N.V)N-V along
 // two perpendicular slopes. Reflection's factor of two cancels
 // the half scale from clip to texture space in planar_gradient.
 let alpha=max(0.,roughness*roughness-PBR_MIN_PERCEPTUAL_ROUGHNESS*PBR_MIN_PERCEPTUAL_ROUGHNESS);
 let v=normalize(planar.eye-world);
 let nv=dot(normal,v);
 let axis=cross(normal,v);
 let refAxis=select(abs(normal.y)<.9,float3(0.,1.,0.),float3(1.,0.,0.));
 let t=normalize(select(dot(axis,axis)>1e-8,axis,cross(normal,refAxis)));
 let b=cross(normal,t);
 let tx=alpha*(nv*t+dot(t,v)*normal);
 let ty=alpha*(nv*b+dot(b,v)*normal);
 let own=planar_uv(mul(float4(world,1.),planar.picture_from_world));
 // Use the angular footprint at infinity to estimate hit distance,
 // then project the colour footprint with the actual reflected leg.
 let far_lobe=float4(own.xy,1.,distance(planar.eye,world)/own.z);
 let lookup=planar_lookup(world,normal,planar_gradient(tx,far_lobe),planar_gradient(ty,far_lobe));
 let x=planar_gradient(tx,lookup);
 let y=planar_gradient(ty,lookup);
 let color=planar_picture.SampleGrad(planar_sampler,lookup.xy,x,y).rgb;
 return float4(max(color,float3(0.))*lookup.z,lookup.z);
}
[shader("fragment")]
float4 planar_fs(float4 position : SV_Position) : SV_Target0 {
 let p=int2(position.xy);
 if (planar_coverage_place(planar_coverage,p)!=planar.place) {
  discard;
 }
 let size=float2(textureDimensions(planar_depth));
 let ndc=float2(position.x/size.x*2.-1.,1.-position.y/size.y*2.);
 let world=mul(float4(ndc,planar_depth[p],1.),planar.world_from_clip);
 let material=gbuffer_material(planar_material[p]);
 let normal=gbuffer_reflection_normal(planar_normal[p],material.coat);
 return planar_radiance(world.xyz/world.w,normal,gbuffer_traced_roughness(material,true));
}
