// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The scene lights that reach a point, and each one as a LightSample.
// Reads `view`, `lights`, `clusters`, local_shadow.wgsl's bindings and
// light_cookie.wgsl's; a
// view's clusters list them (clusters.wgsl). How a light reaches a point is
// light_reach.wgsl's.
// Scene light `index` at `receiver` (SHADOW_RECEIVER_*) with its position,
// its base and coat shading normals and its geometry normal (Surface),
// seen at the view's `pixel`. It does not reach a receiver light_reach says it does not
// reach, or that its shadow, looked up along the geometry normal, at its
// shadow opacity, fully occludes. A light at or below the shadow opacity
// cutoff looks up no shadow. The camera's surfaces take the shadow of a
// light the ray-traced shadow mask holds from the mask, every other
// receiver from the maps. A point in the fog has no side, so a light
// reaches it from any direction; its normals are zero, so its shadow takes
// no normal offset. A surface that `transmits` diffuse light to its other
// side takes a light behind its normal there (a rectangle's on both sides),
// its shadow looked up from the maps, which the mask does not hold, at its
// transmitted lobe's point `back` (surface_transmitted_point), offset along
// the reversed geometry normal, as Bevy 9d12036 shadows its transmitted
// lobe (pbr_functions.wesl 494–513, 555–580); such a light reaches it where
// either side sees it. A point or spot light behind both its normals,
// beyond its sphere (light_faces), lights only that other side:
// light_reach keeps such a light from a surface that passes none through,
// so the front takes none of it either and looks up no shadow for it. `distance_bias_square` raises a point or spot light's
// inverse-square denominator (light_reach): the fog passes its froxel's,
// every surface 0. A spot's cookie scales the radiance of a light that
// reaches a side, on both sides alike (light_cookie): `position_dx`
// and `position_dy`, the receiver's footprint, select its image's level,
// and a light it darkens wholly does not reach. The cookie is taken before
// the shadow, so a light its cookie darkens wholly looks up none (#1050).
//
// A light whose radiance at the receiver, before its shadow, is at most
// LIGHT_SHADOW_LEAST_RADIANCE looks up no shadow either and is taken
// unshadowed.
//
// A loop over a pixel's lights finds the shadow lookups' shared values once
// (local_shadow_pixel) and passes them as `shadow_pixel`
// (scene_light_sample_at); scene_light_sample finds them for one light.

// The least radiance a light's shadow is looked up for: the least positive
// half float, 2^-24. A Lambertian response to less (at most 1 / pi of it)
// is under half that, which a store into the frame's half-float colour
// rounds to zero, so only a specular peak far above one can show such a
// light at all. Godot b130438 looks up an omni or spot shadow only above
// an attenuation of its HALF_FLT_MIN
// (servers/rendering/renderer_rd/shaders/scene_forward_lights_inc.glsl 502
// and 812; half_inc.glsl), MIT (../../LICENSE-godot.txt). Changes: Godot
// compares the attenuation alone, against the least normal half float
// (6.1e-5) where its shaders compute in half floats, and shades no light
// below it; this compares the radiance (colour, attenuation and cookie),
// against the least a half float holds, and keeps the light. A receiver
// 5 mm inside a 9 m range still takes its shadow (#947's, at a radiance of
// 5e-7).
static const float LIGHT_SHADOW_LEAST_RADIANCE=5.9604645e-8;

LightSample scene_light_sample_at(uint index,float3 position,float3 normal,float3 coat_normal,float3 geometry_normal,float2 pixel,uint receiver,bool transmits,float3 back,float distance_bias_square,float3 position_dx,float3 position_dy,inout LocalShadowPixel shadow_pixel) {
 let unreached=LightSample(float3(0.),float3(0.),0.,0.,0.,NO_RECT_LIGHT,0.);
 let light=lights[index];
 let reach=light_reach(light,position,normal,coat_normal,receiver==SHADOW_RECEIVER_MEDIUM||transmits,distance_bias_square);
 if (reach.attenuation<=0.) {
  return unreached;
 }
 let to_light=light.position-position;
 let facing_size=select(light.specular>0.,reach.size,0.);
 let front=!transmits || select(reach.rect, rect_light_faces(light,to_light,normal,coat_normal), light_faces(normal,coat_normal,reach.direction,facing_size));
 let behind=transmits && select(reach.rect, rect_light_rises(to_light,light.half_width,light_rect_half_height(light),-normal), dot(normal,reach.direction)<0.);
 if (!front && !behind) {
  return unreached;
 }
 let cookie=light_cookie(light,position,position_dx,position_dy);
 if (all(cookie<=float3(0.))) {
  return unreached;
 }
 let radiance=light.color*reach.attenuation*cookie;
 // Recover only the dimensionless window. Both sides share it, independent of the cookie.
 let atten_window=select(reach.rect,1.,saturate(reach.attenuation*max(dot(to_light,to_light)+distance_bias_square,.0001)));
 var visibility=select(front, 1., 0.);
 var transmitted=select(behind, 1., 0.);
 // The
 // camera's surfaces take a light the ray-traced shadow mask holds from it
 // (camera_shadow_mask, whose provider the program composes).
 let peak=max(radiance.r,max(radiance.g,radiance.b));
 if ((light.flags&LIGHT_CASTS_SHADOW)!=0u && light.shadow_opacity>SHADOW_OPACITY_CUTOFF && peak>LIGHT_SHADOW_LEAST_RADIANCE) {
  // Faint receivers can simplify the hard fallback only. Keep soft penumbras and rim occlusion.
  let faint=peak<5e-3;
  if (front) {
   var shadow=SHADOW_MASK_NO_SLOT;
   if (receiver==SHADOW_RECEIVER_CAMERA) {
    shadow=camera_shadow_mask(index,pixel);
   }
   if (shadow<0.) {
    shadow=local_shadow_visibility(index,light.position,light.radius,light.range,position,geometry_normal,shadow_pixel,receiver,atten_window,faint);
   }
   visibility=shadow_opacity_visibility(shadow,light.shadow_opacity);
  }
  if (behind) {
   let shadow=local_shadow_visibility(index,light.position,light.radius,light.range,back,-geometry_normal,shadow_pixel,receiver,atten_window,faint);
   transmitted=shadow_opacity_visibility(shadow,light.shadow_opacity);
  }
 }
 if (visibility<=0. && transmitted<=0.) {
  return unreached;
 }
 return LightSample(reach.direction,radiance,visibility,transmitted,light.specular,select(reach.rect, index, NO_RECT_LIGHT),reach.size);
}
LightSample scene_light_sample(uint index,float3 position,float3 normal,float3 coat_normal,float3 geometry_normal,float2 pixel,uint receiver,bool transmits,float3 back,float distance_bias_square,float3 position_dx,float3 position_dy) {
 var shadow_pixel=local_shadow_pixel(pixel,receiver);
 return scene_light_sample_at(index,position,normal,coat_normal,geometry_normal,pixel,receiver,transmits,back,distance_bias_square,position_dx,position_dy,shadow_pixel);
}
