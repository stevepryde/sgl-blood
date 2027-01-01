// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/pmrem.slang>
// Baked specular probe layout (scene/probes.rs), shared by every
// shader that binds a collection[0].
struct BakedProbe {
 float4x4 world_to_local;
 // xyz capture position in the probe's frame, within its proxy; w 1 when
 // the proxy box corrects parallax.
 float4 center;
 float4 influence_min; float4 influence_max; float4 blend;
 float4 proxy_min; float4 proxy_max;
 // The influence's world-space bounding sphere (xyz centre, w radius), for
 // tiled culling (probe_culling.wgsl).
 float4 sphere;
};
// Probes in one collection (baked_specular_probe.rs).
static const uint MAX_PROBES=256u;
// Live probes among them (live_specular_probe.rs).

struct ProbeCollection {
 // x every probe, y the baked ones, which come first: the live probes
 // follow from index y (scene/probes.rs).
 uint4 counts;
 // The world grid over the probes (probe_grid.wgsl): the minimum corner of
 // cell (0,0,0), cells per metre and cells on each axis (none without probes).
 float3 grid_origin;
 float grid_scale;
 uint3 grid_size;
 uint padding;
 BakedProbe probes[MAX_PROBES];
 // The world grid's cells and their probe lists (probe_grid.wgsl,
 // scene/probe_grid.rs), in the collection's buffer.

};
// Tiled culling (probe_culling.wgsl) records each tile's probes as buckets of
// PROBE_BUCKET_PROBES, one u32 mask with a bit per probe, in tiles of
// PROBE_TILE_SIZE by PROBE_TILE_SIZE pixels.
static const uint PROBE_BUCKET_PROBES=32u;
static const uint PROBE_BUCKETS=MAX_PROBES/PROBE_BUCKET_PROBES;
static const uint PROBE_TILE_SIZE=32u;
// Box projection (Lagarde and Zanuttini, "Local Image-based Lighting With
// Parallax-corrected Cubemaps", SIGGRAPH 2012): the reflected ray from the
// receiver meets the proxy box, and the probe is sampled toward that point.
// As Godot's reflection_process (scene_forward_lights_inc.glsl), the hit is
// found in the probe's frame and taken relative to the capture centre there;
// a cube lookup divides by the major axis, so no length is formed. The
// result is a world direction whose major component is one.

float3 probe_parallax_direction(float3 world,float3 direction,BakedProbe probe) {
 let p=(mul(float4(world,1.),probe.world_to_local)).xyz;
 let d=(mul(float4(direction,0.),probe.world_to_local)).xyz;
 let safe=select(d>=float3(0.), float3(1.), float3(-1.))*max(abs(d),float3(0.000001));
 // Outside the proxy, project to its closest boundary, so receivers just
 // past it keep a continuous lookup instead of a seam.
 let projected=clamp(p,probe.proxy_min.xyz,probe.proxy_max.xyz);
 let t0=(probe.proxy_min.xyz-projected)/safe;
 let t1=(probe.proxy_max.xyz-projected)/safe;
 let far_axis=max(t0,t1);
 let t_far=max(0.,min(far_axis.x,min(far_axis.y,far_axis.z)));
 // The hit and the centre both lie in the proxy, which upload keeps within
 // f32::MAX/4 of the frame's origin, so each halved keeps their difference
 // within 2^126, where WGSL's division is accurate; divided by its major
 // axis it rotates back to world without overflow.
 let toward=(projected+d*t_far)*.5-probe.center.xyz*.5;
 let major=max(abs(toward.x),max(abs(toward.y),abs(toward.z)));
 let rotation=float3x3(probe.world_to_local[0].xyz,probe.world_to_local[1].xyz,probe.world_to_local[2].xyz);
 return mul(toward/max(major,0.000001),transpose(rotation));
}
