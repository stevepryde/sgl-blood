// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
float soft_fade(DepthTexture2D effect_depth,float4 clip,float view_depth,float soft_distance) {
 if (soft_distance<=0.) {
  return 1.;
 }
 let z=effect_depth[int2(clip.xy)];
 // A clear depth texel is sky.
 if (z<=0.) {
  return 1.;
 }
 // Whatever projection the view has, a planar reflector's reflected
 // view's clipped one among them (view_depth.wgsl).
 // The fragment's unjittered position: raster offsets clip xy by 2
 // jitter w.
 let ndc=float2(clip.x/view.viewport.x*2.-1.,1.-clip.y/view.viewport.y*2.)-2.*view.jitter;
 let oblique=view_oblique_depth(view.projection,ndc);
 let scene_depth=projected_view_depth(view.projection,z,oblique);
 return clamp((scene_depth-view_depth)/soft_distance,0.,1.);
}
