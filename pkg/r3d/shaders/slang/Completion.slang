// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "ReflectionGbuffer.slang"
#include "ProbeSampling.slang"
#include "Occlusion.slang"
#include <sgl/pmrem.slang>
#include "ProbeCollection.slang"
#include <sgl/fullscreen.slang>
#include "FullscreenVs.slang"
#include "Fog.slang"
#include <sgl/color_space.slang>
#include <sgl/ambient_visibility.slang>

// Source completion: each opaque receiver's ambient occlusion of its ambient
// light, and its environment and probe specular, which the forward pass
// excludes, as probe captures do; and the composition that blends a
// screen-space method's reflections over it. A program composes it with
// the deferred dynamic GI light's provider, source_gi.wgsl or
// source_gi_none.wgsl, exactly one.

// Source-completion camera. With SOURCE_FOG, the frame's fog volume fogs
// what completion and composition write; `fog` holds its slices (fog.wgsl's
// FogLayout, last) and `sky_affect` the share of its fog the sky takes.
// SOURCE_ORTHOGRAPHIC marks an orthographic projection
// (projection_perspective false).
struct SourceCamera {
 float4x4 inverse;
 float4 eye;
 float3 forward;
 uint flags;
 float4 sky_affect;
 FogLayout fog;
};
static const uint SOURCE_FOG=1u;
static const uint DEFER_COMPOSITE=4u;
static const uint SOURCE_ORTHOGRAPHIC=2u;
// The frame's fog volume (stages/fog.wgsl) and its sampler.
[[vk::binding(25, 0)]] Texture3D<float4> source_fog_volume;
[[vk::binding(26, 0)]] SamplerState source_fog_sampler;
// False leaves out environment and probe specular (a diagnostics layer).
[[vk::constant_id(0)]] const bool application_environment_enabled = true;

// The reflection environment: the prefiltered sky's yaw and intensity, the
// width of the screen-space method's fade in perceptual roughness, and the
// alpha roughness below which the method traces a lobe (reflections/mod.rs).
struct ReflectionEnvironment {
 float yaw;
 float intensity;
 float fade;
 float traced;
};
// The frame environment's PMREM atlas and its sampler, as lit group 0
// binds them (environment.wgsl reads them by these names).
[[vk::binding(8, 0)]] Texture2DArray<float4> environment_map;
[[vk::binding(10, 0)]] SamplerState environment_sampler;
[[vk::binding(12, 0)]] ConstantBuffer<ReflectionEnvironment> env;
[[vk::binding(13, 0)]] Texture2D<float4> receiver_material;

// A receiver's specular lobes (specular_lobes.wgsl) from its decoded G-buffer
// normals, view vector and decoded anisotropy vector.
SpecularLobe[2] source_lobes_decoded(float3 base,float3 coat_normal,float3 view,GBufferMaterial material,float4 f0,float4 aniso) {
 let base_dfg=lookup_dfg(source_lookup_tables,environment_sampler,specular_nv(base,view),material.roughness);
 return specular_lobes(base,coat_normal,view,f0.rgb,material.f90,material.roughness,base_dfg,material.coat,material.coat_roughness,aniso,source_lookup_tables,environment_sampler);
}
struct ResolvedGi {
 float4 light;
 float3 specular;
};
// A lobe's environment and probe specular at `world` along `lobe`, occluded
// (occlusion_environment_bent): the probes' by `material_occlusion` and the
// frame's `ambient_occlusion` bent-normal cone, the sky's by those with the
// cascades' directional `sky_visibility`, with lit voxel specular radiance
// filling the occluded sky share where probes do not cover the receiver.
float3 source_occluded_environment(float3 world,SpecularLobe lobe,bool coat,float environment_scale,uint tile,float material_occlusion,float4 ambient_occlusion,float sky_visibility,float3 f0,float3 voxel_specular) {
 let environment=source_environment(world,lobe.direction,lobe.roughness,environment_scale,tile);
 let fill=voxel_specular*environment.sky_share;
 return occlusion_environment_bent(lobe,coat,environment.probes,environment.sky,material_occlusion,ambient_occlusion,sky_visibility,f0,fill);
}
float3 source_world(float z,uint2 id,uint2 size) {
 let uv=(float2(id)+float2(0.5))/float2(size);
 let h=mul(float4(uv*float2(2.,-2.)+float2(-1.,1.),z,1.),source_camera.inverse);
 return h.xyz/h.w;
}
// The fog between the camera and a receiver `view_depth` metres deep at
// pixel `id` of `size`: the light it scatters toward the camera (rgb) and its
// transmittance (a); none without SOURCE_FOG.
float4 source_fog(float view_depth,uint2 id,uint2 size) {
 if ((source_camera.flags&SOURCE_FOG)==0u) {
  return float4(0.,0.,0.,1.);
 }
 let uv=(float2(id)+float2(.5))/float2(size);
 return fog_volume_sample(source_fog_volume,source_fog_sampler,uv,view_depth,sourceFogLayout());
}
// The fog over the sky at pixel `id` of `size`: the volume's fog alone,
// never the air's aerial perspective, which the sky-view table already holds,
// taken by Fog::sky_affect: Godot b130438's mix(sky, fogged sky,
// volumetric_fog_sky_affect)
// (servers/rendering/renderer_rd/shaders/environment/sky.glsl), MIT
// (../../LICENSE-godot.txt), as one mix of the fog with no fog. None without
// SOURCE_FOG.
float4 source_sky_fog(uint2 id,uint2 size) {
 if ((source_camera.flags&SOURCE_FOG)==0u) {
  return float4(0.,0.,0.,1.);
 }
 let uv=(float2(id)+float2(.5))/float2(size);
 let fog=source_fog_volume.SampleLevel(source_fog_sampler, fog_sky_coordinate(uv,sourceFogLayout()), 0.);
 return lerp(float4(0.,0.,0.,1.),fog,source_camera.sky_affect.x);
}
// The view depth of a receiver at `world`.
float source_view_depth(float3 world) {
 return dot(world-source_camera.eye.xyz,source_camera.forward);
}
struct CompletedSource {
 float4 color;
 float4 incident;
 // What composition adds for the traced lobe where no method's result
 // replaces it: its environment and probe specular, fogged (rgb), and the
 // fog's transmittance (a), which fogs that result; 0 where the method
 // traces no lobe here.
 float4 traced_fallback;
};
// A lit receiver's ambient light (gbuffer_ambient) loses what its
// `visibility` (source_visibility) hides: of its diffuse share, what the
// visibility's multi-bounce on its albedo hides (occlusion_diffuse), or the
// visibility alone for a negative sentinel albedo; of its multiple scattering, what its base lobe's specular
// occlusion hides (occlusion_ambient). A screen-space method's traced lobe takes no
// environment specular here: the method's composition adds it by
// confidence from `traced_fallback`, where it is kept on its own, since the
// transparent stage draws into the incident radiance before composition
// runs. Incident radiance includes both lobes so another receiver
// sees the fully lit source, independently of tracing. The ambient light's
// `sky_visibility` is the cascades' a(n) at it. An opaque
// receiver's alpha is 1, as glTF's OPAQUE and MASK modes ignore its
// material's, where lit colour's alpha held its multiple scattering's share;
// the sky keeps `alpha`.
CompletedSource complete_source(float3 scene,float alpha,GBufferAmbient ambient,float3 world,float3 base_normal,float3 coat_normal,float3 view,GBufferMaterial material,float4 f0,float4 aniso,float environment_scale,float z,uint2 id,uint2 size,float traced,float4 occlusion,float3 voxel_specular) {
 var incoming=scene;
 var incident=scene;
 let sky_visibility=ambient.sky_visibility;
 var completed_alpha=alpha;
 var traced_fallback=float4(0.);
 float4 fog = {};
 let defer=(source_camera.flags&DEFER_COMPOSITE)!=0u;
 if (z>0.) {
  completed_alpha=1.;
  fog=source_fog(source_view_depth(world),id,size);
  if (gbuffer_lit(f0)) {
   let material_occlusion=gbuffer_occlusion(f0);
   let visibility=occlusion_visibility(material_occlusion,occlusion.x);
   let lobes=source_lobes_decoded(base_normal,coat_normal,view,material,f0,aniso);
   if (visibility<1.) {
    let base=lobes[SPECULAR_BASE];
    let multi_occlusion=occlusion_multiscatter(base.nv,base.roughness,visibility,f0.rgb);
    incoming=occlusion_ambient(incoming,ambient.diffuse,ambient.multi,occlusion_diffuse(visibility,float3(ambient.albedo)),multi_occlusion);
    incident=incoming;
   }
   let tile=source_probes(id);
   let traced_lobe=specular_traced_lobe(material.coat);
   [ForceUnroll]
   for(var lobe=SPECULAR_BASE;lobe<=SPECULAR_COAT;lobe++) {
    if (lobe==SPECULAR_COAT && material.coat<=0.) {
     continue;
    }
    let environment=source_occluded_environment(world,lobes[lobe],lobe==SPECULAR_COAT,environment_scale,tile,material_occlusion,occlusion,sky_visibility,f0.rgb,voxel_specular)*lobes[lobe].response;
    incident+=environment;
    if (lobe!=traced_lobe || !specular_traces(lobes[lobe].roughness,traced)) {
     incoming+=environment;
    } else {
     // Within binary16's range, so composition never weighs an infinity
     // by a share of 0.
     let transmission=select(defer, 1., fog.a);
     traced_fallback=float4(min(environment*transmission,float3(65504.)),transmission);
    }
   }
  }
 } else {
  fog=source_sky_fog(id,size);
 }
 return CompletedSource(float4(select(defer, incoming, fog_composite(incoming,fog)),completed_alpha),float4(fog_composite(incident,fog),completed_alpha),traced_fallback);
}

// Lit colour, read through finite_scene_color, as is the ambient light
// within it (source_ambient): a texel of either holds +infinity where a lit,
// emissive or ambient value passed binary16's range on a backend that rounds
// overflow to infinity, which an occlusion share, a fog transmittance of 0
// or infinity less infinity would make NaN (#801).
[[vk::binding(0, 0)]] Texture2D<float4> source_scene;
[[vk::binding(3, 0)]] Texture2D<float4> source_normal;
[[vk::binding(4, 0)]] Texture2D<float4> source_f0;
[[vk::binding(5, 0)]] DepthTexture2D source_depth;
[[vk::binding(6, 0)]] ConstantBuffer<SourceCamera> source_camera;
// Lit group 0's lookup tables, for the DFG table (lookup_tables.wgsl).
[[vk::binding(7, 0)]] Texture2DArray<float4> source_lookup_tables;
[[vk::binding(17, 0)]] Texture2D<float4> source_anisotropy;
[[vk::binding(18, 0)]] TextureCubeArray<float4> baked;
[[vk::binding(19, 0)]] StructuredBuffer<ProbeCollection> collection;
// Each tile's probe buckets (probe_culling.wgsl), from its first.
[[vk::binding(21, 0)]] StructuredBuffer<uint> probe_tiles;
uint source_probes(uint2 p) {
 let tiles_x=(textureDimensions(source_depth).x+PROBE_TILE_SIZE-1u)/PROBE_TILE_SIZE;
 return ((p.y/PROBE_TILE_SIZE)*tiles_x+p.x/PROBE_TILE_SIZE)*PROBE_BUCKETS;
}
// Wicked's TiledLighting loads each bucket of the tile as it walks it.
EnvironmentSpecular source_environment(float3 world,float3 direction,float rough,float sky_scale,uint tile) {
 if (!application_environment_enabled) {
  return EnvironmentSpecular(float3(0.),float3(0.),0.);
 }
 var sum=ProbeSum(float3(0.),0.);
 for(var bucket=0u;bucket<collection_buckets();bucket++) {
  sum=collection_bucket(sum,bucket,probe_tiles[tile+bucket],world,direction,rough,environment_sampler);
 }
 return collection_resolve(sum,direction,rough,sky_scale,environment_map,environment_sampler,env.yaw,env.intensity);
}
// The frame's accumulated XeGTAO visibility and bent normal
// (ambient_visibility.wgsl; the opaque stage's ambient occlusion keeps it
// whole, AO-6), or one word of AMBIENT_VISIBILITY_OPEN when ambient
// occlusion is off.
[[vk::binding(22, 0)]] Texture2D<uint4> source_ambient_occlusion;
// Pixel `id`'s ambient visibility texel: its visibility in x, its bent
// normal in yzw.
float4 source_ambient_texel(uint2 id) {
 let p=min(id,textureDimensions(source_ambient_occlusion)-uint2(1u));
 return ambient_visibility_decode(source_ambient_occlusion[p].x);
}
// A lit receiver's visibility with G-buffer F0 `f0` and ambient visibility
// texel `occlusion`: the lesser of its material's occlusion and the frame's
// ambient occlusion (occlusion_visibility).
float source_visibility(float4 f0,float4 occlusion) {
 return occlusion_visibility(gbuffer_occlusion(f0),occlusion.x);
}
// The ambient light within source_scene before occlusion; source_scene's alpha
// holds its multiple scattering's share, diffuse albedo and sky visibility
// (shading/gbuffer.wgsl). Completion takes what each lit receiver's visibility
// hides out of the beauty (complete_source), before adding specular.
[[vk::binding(24, 0)]] Texture2D<float4> source_ambient;
struct CompletionOutput {
 float4 color : SV_Target0;
 float4 incident : SV_Target1;
 float4 traced_fallback : SV_Target2;
};
// Keep fully lit incident radiance separate from the composition base, which
// excludes the traced lobe until compose_screen_space replaces it by confidence.
// Filament 0e1ad7d4 filament/src/details/Renderer.cpp exports
// colorPassOutput.linearColor for SSR history; Godot's screen_space_reflection.glsl samples
// source_last_frame. We complete current-frame environment lighting here instead
// of feeding back previous-frame SSR. No upstream code is copied in this split.
// Fullscreen fragment pass (vertex entry fullscreen_vs) writing MRT color
// attachments so composite, incident and traced_fallback need no STORAGE_BINDING
// and retain hardware lossless framebuffer compression.
[shader("fragment")]
CompletionOutput main(float4 position : SV_Position) {
 let p=int2(position.xy);
 let id=uint2(p);
 let size=textureDimensions(source_scene);
 let c=finite_scene_color(source_scene[p]);
 let z=source_depth[p];
 var lit=false;
 var f0=float4(0.);
 var world=float3(0.);
 var base_normal=float3(0.,0.,1.);
 var coat_normal=float3(0.,0.,1.);
 var view=float3(0.,0.,1.);
 var aniso=float4(0.);
 var environment_scale=1.;
 var material=gbuffer_material(float4(0.));
 var ambient=GBufferAmbient(float3(0.),float3(0.),1.,-1.);
 var occlusion=float4(1.,0.,0.,0.);
 var scene=max(float3(0.),c.rgb);
 // The deferred dynamic GI light, 0 where the pixel has none.
 var deferred=float4(0.);
 var voxel_specular=float3(0.);
 if (z>0.) {
  world=source_world(z,id,size);
  f0=source_f0[p];
  lit=gbuffer_lit(f0);
 }
 if (lit) {
  let anisotropy=gbuffer_load_anisotropy(source_anisotropy,p);
  aniso=gbuffer_anisotropy(anisotropy);
  environment_scale=gbuffer_environment_scale(anisotropy);
  let normals=source_normal[p];
  base_normal=gbuffer_base_normal(normals);
  coat_normal=gbuffer_coat_normal(normals);
  view=pbr_view(world,source_camera.eye.xyz,-source_camera.forward,(source_camera.flags&SOURCE_ORTHOGRAPHIC)==0u);
  material=gbuffer_material(receiver_material[p]);
  let stored=finite_scene_color(source_ambient[p]);
  occlusion=source_ambient_texel(id);
  if (gbuffer_deferred(c.a)) {
   // The cascades' light the camera's lighting left here, times the
   // response it recorded, joins the beauty whole, before completion
   // occludes it with the rest.
   let resolved_gi=source_resolved_light(id,world,base_normal,coat_normal,view,material,aniso,environment_scale);
   deferred=resolved_gi.light;
   voxel_specular=resolved_gi.specular;
   ambient=gbuffer_deferred_ambient(stored,c.a,deferred);
   scene+=ambient.diffuse+ambient.multi;
  } else {
   ambient=gbuffer_ambient(stored,c.a);
   voxel_specular=source_inline_specular(world,base_normal,coat_normal,view,material,aniso,ambient.sky_visibility);
  }
 }
 source_deferred_keep(p,deferred);
 let completed=complete_source(scene,c.a,ambient,world,base_normal,coat_normal,view,material,f0,aniso,environment_scale,z,id,size,env.traced,occlusion,voxel_specular);
 return CompletionOutput(completed.color,completed.incident,completed.traced_fallback);
}

// Screen-space composition, after a screen-space method ran (vertex entry
// fullscreen_vs): the traced lobe's specular is its split-sum response times
// the method's radiance (rgb, premultiplied by its confidence a) plus this
// receiver's specular-occluded environment and probe specular for the rest,
// which completion evaluated and kept (composed_fallback), both fogged as
// source completion fogs: by the fog's transmittance alone, since
// completion added the light it scatters. The method fades out over the last
// env.fade of perceptual roughness below its cutoff (Bevy's SSR over 0.05,
// Godot's over 0.1), so no seam shows where a roughness crosses it. Under a
// blended receiver (the surface depth nearer than the opaque depth) the
// method traced the receiver, which composes its result itself, and world
// rays skipped the pixel: the opaque lobe takes its environment and probe
// specular alone. A pixel whose traced lobe the method does not trace (the
// sky, an unlit surface, a lobe at or above the cutoff) adds nothing and is
// discarded before anything else is read; one neither the method nor a
// world ray hit anything at adds its fallback and reads no surface.
[[vk::binding(28, 0)]] Texture2D<float4> composed_fallback;
[[vk::binding(20, 0)]] Texture2D<float4> screen_space;
// World-space reflection rays (world_reflections.wgsl): radiance premultiplied
// by the share of rays that hit what they reach (a); probes and sky fill the rest.
[[vk::binding(23, 0)]] Texture2D<float4> world_space;
// The surface depth (the Surface contract, specs/sgl3d-architecture.md).
[[vk::binding(27, 0)]] DepthTexture2D source_surface_depth;
[shader("fragment")]
float4 compose_screen_space(float4 position : SV_Position) : SV_Target0 {
 let p=int2(position.xy);
 let fallback=composed_fallback[p];
 if (fallback.a<=0.) {
  discard;
 }
 let z=source_depth[p];
 if (gbuffer_under_receiver(source_surface_depth[p],z)) {
  return float4(fallback.rgb,0.);
 }
 // Either input can be the single zero texel.
 var reflected=float4(0.);
 if (all(uint2(p)<textureDimensions(screen_space))) {
  reflected=screen_space[p];
 }
 var world_hit=float4(0.);
 if (all(uint2(p)<textureDimensions(world_space))) {
  world_hit=world_space[p];
 }
 if (reflected.a<=0. && world_hit.a<=0.) {
  return float4(fallback.rgb,0.);
 }
 let material=gbuffer_material(receiver_material[p]);
 let world=source_world(z,uint2(p),textureDimensions(source_depth));
 let view=pbr_view(world,source_camera.eye.xyz,-source_camera.forward,(source_camera.flags&SOURCE_ORTHOGRAPHIC)==0u);
 let normals=source_normal[p];
 let f0=source_f0[p];
 let response=specular_traced_response(gbuffer_base_normal(normals),gbuffer_coat_normal(normals),view,f0.rgb,material.f90,material.roughness,material.coat,material.coat_roughness,source_lookup_tables,environment_sampler);
 let roughness=gbuffer_traced_roughness(material,true);
 let fade=specular_trace_fade(roughness,sqrt(env.traced),env.fade);
 // Both traces share the roughness fade. Their RGB already includes
 // coverage, so only the remaining environment share needs both alphas.
 let screen_a=saturate(reflected.a);
 let world_a=saturate(world_hit.a);
 let world_share=specular_world_share(screen_a,fade);
 let traced=response*fallback.a*(reflected.rgb*fade+world_hit.rgb*world_share);
 let env_share=max(0.,1.-screen_a*fade-world_a*world_share);
 return float4(traced+fallback.rgb*env_share,0.);
}

FogLayout sourceFogLayout() {
 return FogLayout(source_camera.fog.inverse_length, source_camera.fog.aerial_reach,
                  source_camera.fog.fog_slices, source_camera.fog.aerial_slices);
}
