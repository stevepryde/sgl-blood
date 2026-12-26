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

#if defined(FOG_LIGHTING)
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
