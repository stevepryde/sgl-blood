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
