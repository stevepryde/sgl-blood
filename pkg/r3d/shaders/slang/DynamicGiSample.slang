// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Only transport crosses the half-resolution boundary. The receiver's
// environment scale and local illumination belong to its own pixel.
struct GiTransport {
 float4 bounce;
 float4 sky;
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
 if (gi_coverage(p)==0.) { return GiTransport(float4(0.),float4(0.,0.,0.,1.)); }
 let g=frame.dynamic_gi;
 let v=voxel_diffuse(dynamic_gi_atlas,linear_sampler,g,p,normal,geometry);
#ifdef WORLD_TRACE
 // Secondary reflection rays keep diffuse voxel bounce and reuse its sky
 // visibility instead of running a 576-step glossy cone march per ray hit.
 return GiTransport(v,float4(0.,0.,0.,1.-saturate(v.a)));
#endif
 if (!trace_sky) { return GiTransport(v,float4(0.,0.,0.,1.)); }
 return GiTransport(v,voxel_sky(dynamic_gi_atlas,linear_sampler,g,p,geometry,sky));
}

VolumeLight gi_receiver(float3 p,float3 normal,float scale,float sky_gate,GiTransport t) {
 let escaped=gi_ambient(normal,scale)*(1.-saturate(t.bounce.a))*sky_gate;
 let coverage=gi_coverage(p);
 return VolumeLight(t.bounce.rgb+escaped,t.sky.rgb*coverage,t.sky.a,coverage);
}
