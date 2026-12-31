// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Whether and how strongly a scene light reaches a receiver point: its
// range window, distance and cone, and for a rectangle the half-space in
// front of its face. Scene light sampling (lights.wgsl) and the ray-traced
// shadow trace, which casts a ray only toward a light that reaches its
// receiver, take it alike.
//
// The attenuation is Filament ef1a133's
// shaders/src/surface_light_punctual.fs (getSquareFalloffAttenuation,
// getDistanceAttenuation without its camera-distance fade,
// getAngleAttenuation, getLight's one loop over point and spot lights),
// Apache-2.0 (../../LICENSE-filament.txt), as Bevy's point_light and
// spot_light use it. A rectangle's is Bevy's rect_light
// (crates/bevy_pbr/src/render/pbr_lighting.wesl): one-sided, and faded by
// the range window alone, since its integral over the face falls off with
// distance.
// Whether the pipeline shades rectangle lights: off while the scene holds
// none (view/pipelines.rs), so no sample names one and a scene without them
// pays nothing for their shading.
[[vk::constant_id(11)]] const bool rect_lights_enabled = true;
// Smooth falloff to zero at the range (Bevy's getRangeFalloff).
float light_range_window(float distance_square,float inverse_square_range) {
 let factor=distance_square*inverse_square_range;
 let smooth_factor=saturate(1.-factor*factor);
 return smooth_factor*smooth_factor;
}
// The range window over the inverse square of the distance, taken as at
// least one centimetre, `bias_square` added to its denominator: a point of
// the volumetric fog takes its froxel's squared diagonal there, so that its
// one sample of the froxel cannot spike near the light (fog.wgsl), and a
// surface takes 0, the physical falloff.
float light_distance_attenuation(float distance_square,float inverse_square_range,float bias_square) {
 return light_range_window(distance_square,inverse_square_range)/max(distance_square+bias_square,.0001);
}
// A spot light's cone at the unit direction from the receiver toward it.
float light_angle_attenuation(Light light,float3 to_light) {
 let cosine=dot(light.direction,-to_light);
 let attenuation=saturate(cosine*light.spot_scale+light.spot_offset);
 return attenuation*attenuation;
}
// Whether a front lobe of a surface with base normal `normal` and coat
// normal `coat_normal` can take a light toward unit `direction` of size
// `size` (LightSample.size: a sphere's radius over its distance, a
// directional light's disc radius): a sized light's lobes take its
// representative point (pbr_sized_light), which lies at most `size` from
// `direction`, so where both normals face farther from the light than
// that, no lobe takes it, and every lobe clamps its own cosine elsewhere.
bool light_faces(float3 normal,float3 coat_normal,float3 direction,float size) {
 return dot(normal,direction)>-size || dot(coat_normal,direction)>-size;
}
// Whether any of a rectangle of centre `center`, relative to the receiver,
// and half extents `half_width` and `half_height` lies above the horizon of
// unit normal `normal`: the most that a point of it, center plus or minus
// each half extent, rises along the normal, which one of its corners
// reaches. Below the horizon a lobe about that normal takes none of the
// face. The fits' own horizons are softer (rect_light.wgsl: a sphere stands
// in for the clipped face, and a specular fit's transform tilts the
// horizon), so just below it they still give a trace of light the face does
// not.
bool rect_light_rises(float3 center,float3 half_width,float3 half_height,float3 normal) {
 return dot(normal,center)+abs(dot(normal,half_width))+abs(dot(normal,half_height))>0.;
}
// Whether a front lobe of a surface with base normal `normal` and coat
// normal `coat_normal` can take rectangle `light`, whose centre lies
// `to_light` from it: where its face lies whole below both horizons, none
// does (light_faces for a rectangle).
bool rect_light_faces(Light light,float3 to_light,float3 normal,float3 coat_normal) {
 let half_height=light_rect_half_height(light);
 return rect_light_rises(to_light,light.half_width,half_height,normal) || rect_light_rises(to_light,light.half_width,half_height,coat_normal);
}
// How a scene light reaches a receiver: the unit direction toward its
// position, its attenuation there, 0 where it does not reach, whether it
// is a rectangle the pipeline shades, and its size (LightSample.size): a
// point or spot light's sphere over its distance, a rectangle's none.
struct LightReach {
 float3 direction;
 float attenuation;
 bool rect;
 float size;
};
// How `light` reaches a receiver at `position` with base and coat shading
// normals `normal` and `coat_normal` (Surface). It does not reach a
// receiver it is out of range of, outside the cone of, or behind (a point
// or spot light: where neither normal faces any of its sphere,
// light_faces; a rectangle: not in front of its face, or where its face
// lies below both normals' horizons, rect_light_faces); a point in the fog
// has no side, and a surface that passes diffuse light to its other side
// takes light on both (`both_sides`), so a light reaches either from any
// direction. A point or spot light's inverse square takes
// `distance_bias_square` in its denominator (light_distance_attenuation);
// a rectangle's light, bounded near its face, takes none.
LightReach light_reach(Light light,float3 position,float3 normal,float3 coat_normal,bool both_sides,float distance_bias_square) {
 let unreached=LightReach(float3(0.),0.,false,0.);
 let to_light=light.position-position;
 let distance_square=dot(to_light,to_light);
 if (distance_square<=1e-10) {
  return unreached;
 }
 let inv_distance=rsqrt(distance_square);
 let direction=to_light*inv_distance;
 let rect=rect_lights_enabled&&light.shape==LIGHT_RECT;
 if (rect) {
  // A rectangle lights the half-space in front of its face; clipping its
  // face to the receiver's hemisphere takes the part below its horizon.
  if (dot(light.direction,direction)>=0. || (!both_sides && !rect_light_faces(light,to_light,normal,coat_normal))) {
   return unreached;
  }
  return LightReach(direction,light_range_window(distance_square,light.inverse_square_range),true,0.);
 }
 let size=light.radius*inv_distance;
 let facing_size=select(light.specular>0.,size,0.);
 if (!both_sides && !light_faces(normal,coat_normal,direction,facing_size)) {
  return unreached;
 }
 var attenuation=light_distance_attenuation(distance_square,light.inverse_square_range,distance_bias_square);
 if (spot_lights_enabled) {
  attenuation*=light_angle_attenuation(light,direction);
 }
 return LightReach(direction,attenuation,false,size);
}
