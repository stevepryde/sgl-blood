// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#define DEFERRED_GI
#define WORLD_TRACE
[[vk::constant_id(207)]] const bool ray_textures_enabled = true;
[[vk::constant_id(208)]] const bool ray_directional_lights_enabled = true;
[[vk::constant_id(209)]] const bool ray_voxel_gi_enabled = true;
[[vk::constant_id(210)]] const bool ray_probes_enabled = true;
[[vk::constant_id(211)]] const bool ray_bvh_interiors_enabled = true;
#define INSTANCE_SIZE_INDEX 3
#include "Trace.slang"
#include "Depth.slang"
#include "RasterGbuffer.slang"
[[vk::constant_id(201)]] const bool occlusion_specular_maps_enabled = true;
#include "FogParameters.slang"
#include "NormalTransform.slang"
#include "Noise.slang"

#include "SceneRayCosts.slang"
#include "ProbeSampling.slang"
#include "LightRecords.slang"
#include "Clusters.slang"
#include "DecalRecords.slang"
#include "BindLit.slang"
#include "RasterBindLit.slang"

#include "Anisotropy.slang"
#include "RasterAnisotropy.slang"

#include "WaterRadiance.slang"
#include "SurfaceOptions.slang"
#include "Iridescence.slang"
#include "Sheen.slang"
#include "Pbr.slang"
#include "RasterPbr.slang"

#include "LookupTables.slang"
#include "RasterLookupTables.slang"

#include "Dfg.slang"
#include "SpecularLobes.slang"
#include "RasterSpecularLobes.slang"

#include "Luminance.slang"
#include "Occlusion.slang"
#include "RasterOcclusion.slang"

#include "Octahedral.slang"
#include "Gbuffer.slang"

#include "LightSample.slang"
#include "RectLight.slang"
#include "RasterRectLight.slang"

#include "Environment.slang"
#include "SpecularProbeLevels.slang"
#include "ProbeCollection.slang"
#include "ProbeGrid.slang"
#include "VolumeShare.slang"
#include "LightGrid.slang"
#include "VoxelCones.slang"
#include "DynamicGiSample.slang"
#include "RasterDynamicGiSample.slang"

#include "ShadowSampling.slang"
#include "ShadowMaskSlots.slang"
#include "DirectionalShadow.slang"
#include "LightReach.slang"
#include "DecalAtlas.slang"
#include "LightCookie.slang"
#include "LocalShadow.slang"
#include "Lights.slang"
#include "Decals.slang"
#include "Surface.slang"
#include "LightSurface.slang"
#include "Vertex.slang"
#include "SurfaceRay.slang"
#include "ShadowMaskNone.slang"
#include "ContactShadowNone.slang"
#include "WorldCommon.slang"
#include "WorldLobe.slang"

// World-space reflection rays for what screen-space reflections cannot see:
// moving objects, which baked probes cannot hold, or everything. Ported
// from Wicked Engine (revision 2ff1d9e7b36091d6edf9f823af77e6bc9af20e3b,
// MIT, see LICENSE-wicked.txt): shaders/rtreflectionCS.hlsl, traced through
// the scene ray function set (the portable scene BVH, as ddgi_raytraceCS.hlsl
// traces Wicked's software BVH, or the hardware path's TLAS), each ray's
// direction and density from stochasticSSRHF.hlsli
// (world_reflections_lobe.wgsl). Modified: translated to WGSL; hits
// are shaded as raster shades surfaces (surface_ray.wgsl); rays test all
// scene geometry and reach what `Settings::world_space_reflections` says:
// `Moving`, the closest moving hit, then static any-hit visibility to that
// hit; `All`, the closest hit of either kind, as Wicked's ray traces every
// instance in its reflection mask (rtreflectionCS.hlsl 74–81).
// Every sample reads the same full-resolution receiver pixel (Wicked samples
// depth at a differently offset UV); hashes replace the blue-noise texture.
// Under `Moving`, a miss or a static blocker stores no radiance, no coverage
// (a = 0) and a zero length, so composition keeps probe and sky specular
// there; under `All`, a ray that misses every scene triangle escaped to the
// sky, storing the sharp reflection environment along `direction` with full
// coverage (a = 1) and `-world.range` as its length so rotational hit
// reprojection places the sky at far distance. Which tracing pixels
// trace is the classification's (world_reflections_classify.wgsl), which
// lists them and writes every pixel's unresolved zero first; the trace runs over its
// list, a ray a thread, as FidelityFX SSSR intersects its ray list and the
// AMD FidelityFX SDK 1.1.4 (revision
// c6efa6bf7f2027b3ec94f28578bb5965eabb9e55, MIT, see
// LICENSE-amd-fidelityfx.txt) Hybrid Reflections sample traces its hardware
// rays from theirs (samples/hybridreflections/shaders/Intersect.hlsl
// 273–300).
// The immediate second bounce follows Godot Engine (revision
// ed1daf0bf001b61586d9930840f2f1394092c079, MIT, see LICENSE-godot.txt),
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection.glsl
// 140–143. Use the receiver triangle because depth neighbours can cross
// silhouettes. Excluding that triangle already handles self-intersection.
// Raster identity of each receiver's triangle, excluded from its own ray,
// and its anisotropy/environment_scale texel (`gbuffer_environment_scale`).
[[vk::binding(6, 3)]] Texture2D<uint4> world_source_id;
[[vk::binding(8, 3)]] Texture2D<float4> world_anisotropy;
// The classification's ray list (world_ray_texel) and the trace's targets.
[[vk::binding(9, 3)]] Texture2D<uint4> world_rays;
[[vk::binding(10, 3)]] [format("rgba16f")] WTexture2D<float4> world_indirect;
[[vk::binding(11, 3)]] [format("rgba16f")] WTexture2D<float4> world_direction_pdf;
[[vk::binding(12, 3)]] [format("r32f")] WTexture2D<float4> world_length;

// The rays reach static geometry too (`WorldSpaceReflections::All`), else
// moving objects alone.
[[vk::constant_id(203)]] const bool world_reach_all = false;

struct WorldRay {
 float4 indirect;
 float4 direction_pdf;
 float length;
};
// The ray of the tracing pixel `tracing`, which the classification listed.
WorldRay world_trace_ray(uint2 tracing,int2 pixel) {
 var output=WorldRay(float4(0.),float4(0.),0.);
 let receiver=world_traced_receiver(pixel);
 let uv=(float2(pixel)+.5)*world.full.zw;
 let p=world_position(uv,receiver.depth);
 let v=normalize(world.eye.xyz-p);
 let ggx=world_reflection_ggx(v,receiver.normal,receiver.roughness,world_random(tracing,world.ray_sequence));
 let receiver_id=world_source_id[pixel].xy;
 // Resolve weights the first bounce by its BRDF / PDF. Keep that draw
 // intact. The second bounce redirects the radiance lookup only.
 var direction=normalize(ggx.xyz);
 output.direction_pdf=float4(direction,ggx.w);
 let plane=scene_receiver_plane(receiver_id);
 let face=faceforward(plane.normal,-v,plane.normal);
 let has_face=dot(face,face)>0.;
 // Project depth-rounded points onto the recovered triangle plane when they
 // sit below it within depth-rounding distance, then lift by a tight ULP
 // offset (16 ULPs, ~2 mm at 1 km) so grazing rays clear adjacent triangles
 // without jumping small nearby blockers (Falcor computeRayOrigin, Godot SSR).
 var origin=p;
 if (has_face) {
  let plane_delta=dot(plane.pointValue-p,face);
  let snap_limit=max(.02,2e-3*length(world.eye.xyz-p));
  let on_plane=select(plane_delta>0. && plane_delta<=snap_limit, p+face*plane_delta, p);
  origin=scene_offset_ray_origin(on_plane,face,1./65536.,16.);
  if (dot(direction,face)<0.) {
   direction=normalize(reflect(direction,face));
  }
 }
 // Direct queries must reach distant geometry. Keep positive hit
 // distances in R32Float for virtual depth, and negative world.range for sky.
 let limit=select(world.direct!=0u, WORLD_FLT_MAX, world.range);
 let ray=SceneRay(float4(origin,.01),float4(direction,limit));
 // One trace call site for both `All` (one nearest query) and `Moving`
 // (nearest moving hit followed by static any-hit visibility to that hit), so
 // the ray traversal and predicate are inlined once.
 var raw=RawSceneHit(uint4(0u),float4(0.));
 let steps=select(world_reach_all, 1u, 2u);
 for (var step=0u;step<steps;step++) {
  var trace_ray=ray;
  var kinds=select(world_reach_all, SCENE_KINDS_ALL, SCENE_KIND_MOVING);
  var any_hit=false;
  var open_end=false;
  if (step==1u) {
   // Under `Moving`, a static blocker before the closest moving hit leaves
   // probes/sky in charge.
   trace_ray=SceneRay(ray.origin,float4(direction,raw.coords.x));
   kinds=SCENE_KIND_STATIC;
   any_hit=true;
   open_end=true;
  }
  let traced=scene_trace(trace_ray,kinds,any_hit,receiver_id,SCENE_SIDES_AS_RASTER,open_end);
  if (step==0u) {
   raw=traced;
   if (raw.intersection.x==0u) { break; }
  } else if (traced.intersection.x!=0u) {
   return output;
  }
 }
 // Resolve the miss after traversal. Returning sky radiance from the
 // query loop can lose individual channels and the ray length on Metal.
 if (raw.intersection.x==0u) {
  if (world_reach_all) {
   let env_scale=world_anisotropy[clamp(pixel,int2(0),int2(textureDimensions(world_anisotropy))-1)].w;
   let sky=max(float3(0.),collection_sky_radiance(environment_map,environment_sampler,direction,0.,frame.reflection_yaw,frame.reflection_intensity))*env_scale;
   output.indirect=float4(sky,1.);
   output.length=-world.range;
  }
  return output;
 }
 let hit=scene_decode_hit(raw,origin,direction);
 let spread=world_reflection_spread(receiver.roughness);
 output.indirect=float4(shade_ray_hit(hit,-direction,SHADOW_RECEIVER_CAPTURE,spread),1.);
 output.length=hit.distance;
 return output;
}
void world_trace_group(uint3 group,uint lane) {
 let index=(group.y*WORLD_GROUP_ROW+group.x)*WORLD_TRACE_THREADS+lane;
 // A ray a tracing pixel at most, whatever the count holds (AR-12).
 if (index>=min(world.rays,uint(world.reduced.x)*uint(world.reduced.y))) {
  return;
 }
 let pixel=world_unpack_ray(world_rays[world_ray_texel(index)].x);
 let tracing=pixel/world_downscale();
 let ray=world_trace_ray(tracing,int2(pixel));
 world_indirect.Store(tracing, ray.indirect);
 world_direction_pdf.Store(tracing, ray.direction_pdf);
 world_length.Store(tracing, float4(ray.length));
}
[shader("compute")]
[numthreads(WORLD_TRACE_THREADS,1,1)]
void world_trace(uint3 group : SV_GroupID,uint lane : SV_GroupIndex) {
 world_trace_group(group,lane);
}
[shader("compute")]
[numthreads(WORLD_TRACE_THREADS,1,1)]
void world_trace_observed(uint3 group : SV_GroupID,uint lane : SV_GroupIndex) {
 world_trace_group(group,lane);
 scene_store_costs(group.y*WORLD_GROUP_ROW+group.x,lane,0u,scene_ray_work);
}
