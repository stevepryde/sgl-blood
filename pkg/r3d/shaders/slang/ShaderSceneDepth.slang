// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Only the Extended camera blend pass binds a read-only opaque depth and
// volume layers. Other passes keep the same material API without reads.
#ifndef SGL_SCENE_DEPTH
bool scene_depth_available() { return false; }
float scene_depth(float2 pixel) { return 0.; }
float scene_depth_behind(SurfaceContext ctx) { return 0.; }
VolumePath scene_volume_path(SurfaceContext ctx) { return VolumePath(0.,VOLUME_NONE); }
#else
bool scene_depth_available() { return true; }

int2 scene_depth_texel(float2 pixel) {
 let last=int2(textureDimensions(blended_scene_depth))-1;
 return clamp(int2(floor(pixel)),int2(0),last);
}
// Remove raster jitter before computing the ray slope for oblique mirrors.
float scene_oblique_depth(float2 pixel) {
 let ndc=float2(pixel.x/view.viewport.x*2.-1.,1.-pixel.y/view.viewport.y*2.)-2.*view.jitter;
 return view_oblique_depth(view.projection,ndc);
}
float scene_depth(float2 pixel) {
 let z=blended_scene_depth[scene_depth_texel(pixel)];
 return projected_view_depth(view.projection,z,scene_oblique_depth(pixel));
}
// View depth measures axial distance. Perspective rays can cross a
// longer segment, while orthographic rays always follow the view axis.
float scene_along_ray(SurfaceContext ctx,float depth) {
 let difference=max(depth,0.);
 if (!projection_perspective(view.projection)) {
  return min(difference,SCENE_DEPTH_FAR);
 }
 let position=mul(float4(ctx.position,1.),view.view).xyz;
 return min(difference*length(position)/max(-position.z,1e-6),SCENE_DEPTH_FAR);
}
float scene_depth_behind(SurfaceContext ctx) {
 return scene_along_ray(ctx,scene_depth(ctx.pixel)-ctx.view_depth);
}

// Allow for rounding between the depth target and interpolated position.
// Coincident entry and exit faces at a silhouette give zero path length.
static const float SCENE_VOLUME_SAME_FACE=1e-4;
bool scene_exit_ahead(float z,float opaque,float nearest,float slope) {
 return z>opaque && projected_view_depth(view.projection,z,slope)<nearest;
}
VolumePath scene_volume_path(SurfaceContext ctx) {
 if (blended_trace.volumes==0u || (material.flags&MATERIAL_SURFACE_REFRACTION)!=0u) {
  return VolumePath(0.,VOLUME_NONE);
 }
 let texel=scene_depth_texel(ctx.pixel);
 let opaque=blended_scene_depth[texel];
 let slope=scene_oblique_depth(ctx.pixel);
 let nearest=ctx.view_depth*(1.-SCENE_VOLUME_SAME_FACE);
 let first=blended_volume_exit[texel];
 if (ctx.front) {
  // The layers use reversed Z and do not test opaque depth. Stop at the
  // opaque surface if the first exit behind us would be occluded.
  let to_opaque=scene_along_ray(ctx,projected_view_depth(view.projection,opaque,slope)-ctx.view_depth);
  if (first<=opaque) {
   return VolumePath(to_opaque,VOLUME_OPAQUE);
  }
  let first_depth=projected_view_depth(view.projection,first,slope);
  if (first_depth>=nearest) {
   return VolumePath(scene_along_ray(ctx,first_depth-ctx.view_depth),VOLUME_EXIT);
  }
  let second=blended_volume_second_exit[texel];
  if (second<=opaque) {
   return VolumePath(to_opaque,VOLUME_OPAQUE);
  }
  let second_depth=projected_view_depth(view.projection,second,slope);
  if (second_depth>=nearest) {
   return VolumePath(scene_along_ray(ctx,second_depth-ctx.view_depth),VOLUME_EXIT);
  }
  return VolumePath(to_opaque,VOLUME_HIDDEN);
 }
 // A back face sees the nearest entry, or the eye if the camera is
 // inside. Another exit ahead obscures that segment unless it precedes
 // the entry and the next exit is this face or farther away.
 let from_eye=scene_along_ray(ctx,ctx.view_depth);
 let entry=blended_volume_entry[texel];
 let entry_depth=projected_view_depth(view.projection,entry,slope);
 let entered=entry>opaque && entry_depth<ctx.view_depth*(1.+SCENE_VOLUME_SAME_FACE);
 let ahead=scene_exit_ahead(first,opaque,nearest,slope);
 if (entered && (!ahead || (first>entry && !scene_exit_ahead(blended_volume_second_exit[texel],opaque,nearest,slope)))) {
  return VolumePath(scene_along_ray(ctx,ctx.view_depth-entry_depth),VOLUME_ENTRY);
 }
 return VolumePath(from_eye,ahead ? VOLUME_HIDDEN : VOLUME_EYE);
}
#endif
