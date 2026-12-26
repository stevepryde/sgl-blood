// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The frame's environment: its panorama and prefiltered PMREM atlas. Programs
// bind them through bind_lit or bind_unlit.
float2 panorama_uv(float3 direction,float rotation) {
 // Inverse scene rotation, matching Three.js background/environmentRotation.
 let c=cos(rotation);
 let s=sin(rotation);
 let d=float3(c*direction.x-s*direction.z,direction.y,s*direction.x+c*direction.z);
 return float2(atan2(d.z,d.x)/6.2831853+0.5,acos(clamp(d.y,-1.,1.))/3.14159265);
}

#if defined(FOG_LIGHTING) || defined(DEFERRED_GI)
float3 sample_environment(float3 direction,float roughness) {
 let d=pmrem_direction(direction,frame.hemisphere_ground_yaw.w);
 return pmrem_sample(environment_map,environment_sampler,d,roughness)*frame.backdrop_color_intensity.w;
}
float3 diffuse_environment(float3 normal) {
 // Procedural axes arrive with w=1 when the sky table is current.
 // Prepared maps keep sampling their full diffuse PMREM outside GI.
 if (frame.diffuse_sky[0].w!=0.) { return projected_sky(normal); }
 return sample_environment(normal,1.);
}

// Six cosine-weighted axes. Static maps already supply a diffuse PMREM.
// A missing environment binds black. Hemisphere fill is irradiance.
float3 projected_sky(float3 n) {
 let w=n*n;
 let faces=uint3(0u,2u,4u)+select(n<float3(0.), uint3(1u), uint3(0u));
 return (w.x*frame.diffuse_sky[faces.x].rgb+w.y*frame.diffuse_sky[faces.y].rgb+w.z*frame.diffuse_sky[faces.z].rgb)*frame.backdrop_color_intensity.w;
}

#endif

#ifdef DEFERRED_GI
// The frame's ambient along `normal` as irradiance / PI: the environment's
// diffuse light, scaled by the receiver's `environment_scale`, and the
// hemisphere fill, which a receiver takes in the share the volumes leave it
// (surface_irradiance; source completion's deferred dynamic GI light).
float3 frame_ambient(float3 normal,float environment_scale) {
 return diffuse_environment(normal)*environment_scale+pbr_hemisphere(normal,frame.hemisphere_sky_intensity.xyz,frame.hemisphere_ground_yaw.xyz,frame.hemisphere_sky_intensity.w)/3.14159265359;
}

// Viewer-distance-attenuated ambient fill for sky-occluded interiors
// (FrameInput::ambient_floor, D-190), in irradiance / PI: sky/ground
// hemisphere fill weighted by saturate(1 - sky_visibility) and attenuated
// smoothly from 1 at and within near_distance down to far_scale at and beyond
// far_distance. Camera views only; callers exclude probe hits and static
// reflection probe captures.
float3 frame_ambient_floor(float3 position,float3 eye,float3 normal,float sky_visibility) {
 if ((frame.flags&FRAME_AMBIENT_FLOOR)==0u) {
  return float3(0.);
 }
 let occluded=saturate(1.-sky_visibility);
 if (occluded<=0.) {
  return float3(0.);
 }
 let d=distance(position,eye);
 var reach=frame.ambient_floor_far_scale;
 if (d<=frame.ambient_floor_sky_near.w) {
  reach=1.;
 } else if (d<frame.ambient_floor_ground_far.w) {
  reach=lerp(1.,frame.ambient_floor_far_scale,smoothstep(frame.ambient_floor_sky_near.w,frame.ambient_floor_ground_far.w,d));
 }
 return pbr_hemisphere(normal,frame.ambient_floor_sky_near.xyz,frame.ambient_floor_ground_far.xyz,occluded*reach);
}

float3 gi_ambient(float3 n,float scale) {
 return scale*projected_sky(n)+pbr_hemisphere(n,frame.hemisphere_sky_intensity.xyz,frame.hemisphere_ground_yaw.xyz,frame.hemisphere_sky_intensity.w)/3.14159265359;
}
#endif
