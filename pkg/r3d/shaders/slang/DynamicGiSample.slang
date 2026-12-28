// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Only transport crosses the half-resolution boundary. The receiver's
// environment scale and local illumination belong to its own pixel.
struct GiTransport {
 float4 bounce;
 float3 specular;
 float visibility;
};
float gi_coverage(float3 p) {
#ifdef WORLD_TRACE
 if (!ray_voxel_gi_enabled) { return 0.; }
#endif
 let g=frame.dynamic_gi;
 if (g.count==0u) { return 0.; }
 return voxel_share(g,voxel_radius(g,p),g.cascades[g.count-1u].origin_cell.w);
}
bool gi_sky_active() {
 return (frame.flags&(FRAME_SKY_ENVIRONMENT|FRAME_AMBIENT_FLOOR))!=0u;
}
GiTransport gi_transport_sky(float3 p,float3 geometry,float3 normal,float4 sky,bool trace_sky) {
 if (gi_coverage(p)==0.) { return GiTransport(float4(0.),float3(0.),1.); }
 let g=frame.dynamic_gi;
 let v=voxel_diffuse(dynamic_gi_atlas,linear_sampler,g,p,normal,geometry);
 if (!trace_sky) { return GiTransport(v,float3(0.),1.); }
 let s=voxel_sky(dynamic_gi_atlas,linear_sampler,g,p,geometry,sky);
 return GiTransport(v,s.rgb,s.a);
}

VolumeLight gi_receiver(float3 p,float3 normal,float scale,float sky_gate,GiTransport t) {
 let share=gi_coverage(p);
 let escaped=gi_ambient(normal,scale)*(1.-saturate(t.bounce.a))*sky_gate;
 return VolumeLight(t.bounce.rgb+escaped,t.specular*share,t.visibility,share);
}
