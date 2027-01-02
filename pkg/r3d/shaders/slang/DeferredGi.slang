// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Completion.slang"
#include <sgl/ambient_visibility.slang>
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "VolumeShare.slang"
#include "Environment.slang"
#include "LightGrid.slang"
#include "VoxelCones.slang"
#include "DynamicGiSample.slang"
#include <sgl/dimensions.slang>
// Deferred GI shares its receiver calculation with inline shading.
// The half-rate pass and completion fallback use the same G-buffer inputs.
[[vk::binding(0, 1)]] ConstantBuffer<Frame> frame;
[[vk::binding(1, 1)]] Texture3D<float4> dynamic_gi_atlas;
[[vk::binding(4, 1)]] Texture3D<float4> light_grid;
[[vk::binding(2, 1)]] SamplerState linear_sampler;
// The light, 0 at every other pixel, for DiagnosticTarget::DynamicGiLight
// while source_gi_light_enabled; a stand-in otherwise.
[[vk::binding(3, 1)]] [format("rgba32f")] WTexture2D<float4> source_gi_light;
[[vk::constant_id(1)]] const bool source_gi_light_enabled = false;
[[vk::constant_id(2)]] const bool source_gi_sky_enabled = true;

bool source_needs_sky() {
 return source_gi_sky_enabled && (gi_sky_active() || source_gi_light_enabled);
}
float4 source_sky(float3 base,float3 geometry,float3 v,GBufferMaterial m,float4 aniso) {
 return specular_dominant_sky_direction(base,geometry,geometry,v,m.roughness,m.coat,m.coat_roughness,aniso);
}
[[vk::binding(5, 1)]] Texture2D<float4> half_light;
[[vk::binding(6, 1)]] Texture2D<uint4> half_sky;
struct HalfGi {
 float4 bounce : SV_Target0;
 uint4 sky : SV_Target1;
};
static const uint GI_BLOCK = 4u;
// Only a continuous patch can share the diffuse cone integral. The
// normals can differ by at most 0.1 in length, so the maximum rise
// across a quarter cell is 0.025 cells. Reject nearby parallel layers
// too. A negative alpha selects the original per-pixel path.
[shader("fragment")]
float4 receiver_gi(float4 position : SV_Position) : SV_Target0 {
 let size=textureDimensions(source_depth);
 let origin=2u*uint2(position.xy);
 let cell=frame.dynamic_gi.cascades[0].origin_cell.w;
 var first=float3(0.);
 var axis=float3(0.);
 var centre=float3(0.);
 var sum=float3(0.);
 for(var i=0u;i<GI_BLOCK;i++){
  let id=origin+uint2(i&1u,i>>1u);
  if (any(id>=size)) { return float4(-1.); }
  let p=int2(id);
  let z=source_surface_depth[p];
  if (!gbuffer_under_receiver(z,source_depth[p])) { return float4(-1.); }
  let world=source_world(z,id,size);
  let normal=gbuffer_receiver_lobe(receiver_material[p]).normal;
  if (i==0u) { first=world; axis=normal; }
  let delta=world-first;
  if (dot(delta,delta)>.0625*cell*cell || dot(axis,normal)<.995 ||
      abs(dot(delta,axis))>.025*cell) { return float4(-1.); }
  centre+=world*.25;
  sum+=normal;
 }
 let n=normalize(sum);
 let t=gi_transport_sky(centre,n,n,float4(0.),false);
 return min(t.bounce,float4(65504.));
}
// RGBA32Uint packs cone slope and unorm16 sky visibility in raw.y,
// specular blue and the 1-based representative slot (0 if absent) in raw.w.
// Bounce alpha stays in half_light.
[shader("fragment")]
HalfGi resolve_gi(float4 position : SV_Position) {
 let size=textureDimensions(source_scene);
 let origin=2u*uint2(position.xy);
 let need_sky=source_needs_sky();
 // Pick the first lit texel before tracing so lanes choosing different
 // offsets share one traversal.
 var z=0.;
 var i=0u;
 for(;i<GI_BLOCK;i++){
  let id=origin+uint2(i&1u,i>>1u);
  if (any(id>=size)) { continue; }
  let p=int2(id);
  if (!gbuffer_deferred(source_scene[p].a)) { continue; }
  z=source_depth[p];
  if (z<=0. || !gbuffer_lit(source_f0[p])) { continue; }
  break;
 }
 if (i==GI_BLOCK) { return HalfGi(float4(0.),uint4(0u)); }
 let id=origin+uint2(i&1u,i>>1u);
 let p=int2(id);
 let world=source_world(z,id,size);
 let normals=source_normal[p];
 let base=gbuffer_base_normal(normals);
 let geometry=gbuffer_coat_normal(normals);
 var sky=float4(0.,0.,1.,1.);
 if (need_sky) {
  let view=pbr_view(world,source_camera.eye.xyz,-source_camera.forward,(source_camera.flags&SOURCE_ORTHOGRAPHIC)==0u);
  let anisotropy=gbuffer_load_anisotropy(source_anisotropy,p);
  sky=source_sky(base,geometry,view,gbuffer_material(receiver_material[p]),gbuffer_anisotropy(anisotropy));
 }
 let t=gi_transport_sky(world,geometry,base,sky,need_sky);
 let spec=min(float3(65504.),t.sky.rgb);
 return HalfGi(
  min(float4(65504.),t.bounce),
  uint4(
   packHalf2(octahedral_encode(sky.xyz)),
   (packHalf2(float2(sky.w,0.))&0xffffu)|(uint(round_even(saturate(t.sky.a)*65535.))<<16u),
   packHalf2(spec.rg),
   (packHalf2(float2(spec.b,0.))&0xffffu)|((i+1u)<<16u)
  )
 );
}
GiTransport source_transport(uint2 id,float3 world,float3 base,float3 geometry,float4 sky,bool need_sky) {
 // The local pixel's grid weight gates both channels, even when a
 // neighbouring half-resolution representative is inside the volume.
 if (gi_coverage(world)==0.) { return GiTransport(float4(0.),float4(0.,0.,0.,1.)); }
 var bounce=float4(0.);
 var support=0.;
 let dims=textureDimensions(half_light);
 if (dims.x>1u) {
  let home=id/2u;
  if (all(home<dims)) {
   let raw=half_sky[home];
   let home_slot=raw.w>>16u;
   if (home_slot>0u) {
    let home_code=home_slot-1u;
    let home_q=2u*home+uint2(home_code&1u,home_code>>1u);
    if (all(home_q==id)) {
     let home_spec=float3(unpackHalf2(raw.z),unpackHalf2(raw.w).x);
     let home_vis=float(raw.y>>16u)*(1./65535.);
     let b=half_light[home];
     return GiTransport(b,select(need_sky, float4(home_spec,home_vis), float4(0.,0.,0.,select(source_gi_sky_enabled, 1., 1.-saturate(b.a)))));
    }
   }
  }
  let size=textureDimensions(source_scene);
  let inv_z=1./source_view_depth(world);
  var visibility=0.;
  var spec_sum=float3(0.);
  var compatible=0.;
  var sum=float4(0.);
  let parity=id&uint2(1u);
  [ForceUnroll]
  for(var i=0u;i<GI_BLOCK;i++){
   let dx=i&1u;
   let dy=i>>1u;
   if (dx>parity.x || dy>parity.y) { continue; }
   let tap=home+uint2(dx,dy);
   if (any(tap>=dims)) { continue; }
   let raw=half_sky[tap];
   let slot=raw.w>>16u;
   if (slot==0u) { continue; }
   let code=slot-1u;
   let meta_w=unpackHalf2(raw.y).x;
   let tap_vis=float(raw.y>>16u)*(1./65535.);
   let q=2u*tap+uint2(code&1u,code>>1u);
   let kernel=saturate(float2(1.)-.5*abs(float2(q)-float2(id)));
   let spatial=kernel.x*kernel.y;
   if (spatial==0.) { continue; }
   let pointValue=source_world(source_depth[q],q,size);
   let normal=gbuffer_base_normal(source_normal[q]);
   let weight=bilateral_weight(spatial,pointValue-world,inv_z,base,normal);
   if (weight<=0.) { continue; }
   sum+=weight*half_light[tap];
   if (need_sky) {
    // Match the voxel grid's angular resolution (~14 deg minimum cone) so
    // normal-mapped glossy surfaces reuse half-res sky samples across 2x2 blocks
    // instead of falling back to full-res 576-step voxel_sky marches.
    let slope=max(min(meta_w,sky.w),.25);
    let alignment=min(.999,rsqrt(1.+slope*slope));
    if (dot(octahedral_decode(unpackHalf2(raw.x)),sky.xyz)>=alignment && abs(meta_w-sky.w)<=.25) {
     visibility+=weight*tap_vis;
     spec_sum+=weight*float3(unpackHalf2(raw.z),unpackHalf2(raw.w).x);
     compatible+=weight;
    }
   }
   support+=weight;
  }
  if (support>.01) {
   bounce=sum/support;
   if (!need_sky) {
    return GiTransport(bounce,float4(0.,0.,0.,select(source_gi_sky_enabled, 1., 1.-saturate(bounce.a))));
   }
   if (compatible>.01) {
    return GiTransport(bounce,float4(spec_sum/compatible,saturate(visibility/compatible)));
   }
  }
 }
 // A missing diffuse sample and an incompatible glossy lobe both need
 // the same sky walk. Reconverge here so a wave traces it only once.
 if (support<=.01) {
  bounce=voxel_diffuse(dynamic_gi_atlas,linear_sampler,frame.dynamic_gi,world,base,geometry);
 }
 if (!need_sky) { return GiTransport(bounce,float4(0.,0.,0.,select(source_gi_sky_enabled, 1., 1.-saturate(bounce.a)))); }
 return GiTransport(bounce,voxel_sky(dynamic_gi_atlas,linear_sampler,frame.dynamic_gi,world,geometry,sky));
}
ResolvedGi source_resolved_light(uint2 id,float3 world,float3 base,float3 geometry_normal,float3 v,GBufferMaterial material,float4 aniso,float environment_scale) {
 let need_sky=source_needs_sky();
 var sky=float4(0.,0.,1.,1.);
 if (need_sky) {
  sky=source_sky(base,geometry_normal,v,material,aniso);
 }
 let t=source_transport(id,world,base,geometry_normal,sky,need_sky);
 let field=grid_sample(world,geometry_normal);
 let gi=gi_receiver(world,base,environment_scale,1.-field.a,t);
 let indirect=grid_indirect(field,base,environment_scale,gi);
 let floor_light=frame_ambient_floor(world,source_camera.eye.xyz,base,indirect.a);
 let spec=select((frame.flags&FRAME_SKY_ENVIRONMENT)!=0u, gi.specular*(1.-field.a), float3(0.));
 return ResolvedGi(float4(indirect.rgb+floor_light,indirect.a),spec);
}
float3 source_inline_specular(float3 world,float3 base,float3 geometry_normal,float3 v,GBufferMaterial material,float4 aniso,float sky_visibility) {
 if (sky_visibility>=.999 || (frame.flags&FRAME_SKY_ENVIRONMENT)==0u) { return float3(0.); }
 let share=gi_coverage(world);
 if (share<=0.) { return float3(0.); }
 let sky=source_sky(base,geometry_normal,v,material,aniso);
 let s=voxel_sky(dynamic_gi_atlas,linear_sampler,frame.dynamic_gi,world,geometry_normal,sky);
 let field=grid_sample(world,geometry_normal);
 return s.rgb*(share*(1.-field.a));
}
// Keeps pixel `p`'s deferred light `light` (0 where it has none) for
// diagnostics.
void source_deferred_keep(int2 p,float4 light) {
 if (source_gi_light_enabled) {
  source_gi_light.Store(p, light);
 }
}
