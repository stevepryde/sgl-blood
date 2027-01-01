// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "ReflectionGbuffer.slang"
#include "PlanarCoverage.slang"
#include <sgl/fullscreen.slang>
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
// The picture's radiance, premultiplied by the confidence in it, and that
// confidence, for a surface point `world` of the reflector whose traced
// lobe's normal is `normal`, seen from the viewer's eye. The picture
// holds, at the point's own texel, what the mirror direction reaches and,
// in its depth, how far that is: the texel sampled is where the surface's
// own reflected ray reaches that distance, so a surface in the plane with
// the plane's normal reads its own texel and a mapped normal bends the
// picture by the angle it turns the ray, less for what is near (D-77). A
// ray the normal turns into the plane is mirrored back out of it; one that
// leaves behind the reflected camera reaches nothing the picture holds.
float3 planar_lookup(float3 world,float3 normal) {
 let own=planar_uv(mul(float4(world,1.),planar.picture_from_world));
 var direction=reflect(normalize(world-planar.eye),normal);
 let away=dot(direction,planar.plane.xyz);
 if (away<0.) {
  direction-=2.*away*planar.plane.xyz;
 }
 let size=float2(textureDimensions(planar_picture_depth));
 let texel=clamp(int2(own.xy*size),int2(0),int2(size)-int2(1));
 let depth=planar_picture_depth[texel];
 // Nothing drawn (the sky): the ray's direction alone places it.
 var aim=mul(float4(direction,0.),planar.picture_from_world);
 if (depth>0.) {
  let hit=mul(float4(own.x*2.-1.,1.-own.y*2.,depth,1.),planar.world_from_picture);
  aim=mul(float4(world+direction*distance(hit.xyz/hit.w,world),1.),planar.picture_from_world);
 }
 if (aim.w<=0.) {
  return float3(0.);
 }
 let uv=planar_uv(aim).xy;
 return float3(uv,planar_confidence(own.xy,uv));
}
float4 planar_radiance(float3 world,float3 normal) {
 let lookup=planar_lookup(world,normal);
 let uv=lookup.xy;
 let confidence=lookup.z;
 return float4(max(planar_picture.SampleLevel(planar_sampler, uv, 0.).rgb,float3(0.))*confidence,confidence);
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
 return planar_radiance(world.xyz/world.w,normal);
}
