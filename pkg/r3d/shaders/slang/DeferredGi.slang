// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Completion.slang"
#include "Bilateral.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "VolumeShare.slang"
#include "Environment.slang"
#include "LightGrid.slang"
#include "VoxelCones.slang"
#include "DynamicGiSample.slang"
#include "Dimensions.slang"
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

bool source_needs_sky() {
 return gi_sky_active() || source_gi_light_enabled;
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
// Negative alpha means no representative. Integer pairs encode its
// offset in the 2x2 block, leaving [0,1] for sky visibility.
static const uint GI_BLOCK = 4u;
[shader("fragment")]
HalfGi resolve_gi(float4 position : SV_Position) {
 let size=textureDimensions(source_scene);
 let origin=2u*uint2(position.xy);
 let need_sky=source_needs_sky();
 for(var i=0u;i<GI_BLOCK;i++){
  let id=origin+uint2(i&1u,i>>1u);
  if (any(id>=size)) { continue; }
  let p=int2(id);
  if (!gbuffer_deferred(source_scene[p].a)) { continue; }
  let z=source_depth[p];
  if (z<=0. || !gbuffer_lit(source_f0[p])) { continue; }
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
  let spec=min(float3(65504.),t.specular);
  return HalfGi(
   min(float4(65504.),t.bounce),
   uint4(
    packHalf2(octahedral_encode(sky.xyz)),
    packHalf2(float2(sky.w,t.visibility+2.*float(i))),
    packHalf2(spec.rg),
    packHalf2(float2(spec.b,0.))
   )
  );
 }
 return HalfGi(float4(0.),uint4(0u,packHalf2(float2(0.,-1.)),0u,0u));
}
GiTransport source_transport(uint2 id,float3 world,float3 base,float3 geometry,float4 sky,bool need_sky) {
 let dims=textureDimensions(half_light);
 if (dims.x>1u) {
  let home=id/2u;
  if (all(home<dims)) {
   let raw=half_sky[home];
   let home_meta=unpackHalf2(raw.y);
   if (home_meta.y>=0.) {
    let home_code=uint(home_meta.y*.5);
    let home_q=2u*home+uint2(home_code&1u,home_code>>1u);
    if (all(home_q==id)) {
     let home_spec=float3(unpackHalf2(raw.z),unpackHalf2(raw.w).x);
     return GiTransport(half_light[home],select(need_sky, home_spec, float3(0.)),select(need_sky, saturate(home_meta.y-2.*float(home_code)), 1.));
    }
   }
  }
  let size=textureDimensions(source_scene);
  let inv_z=1./source_view_depth(world);
  var visibility=0.;
  var spec_sum=float3(0.);
  var compatible=0.;
  var sum=float4(0.);
  var support=0.;
  let parity=id&uint2(1u);
  for(var i=0u;i<GI_BLOCK;i++){
   let dx=i&1u;
   let dy=i>>1u;
   if (dx>parity.x || dy>parity.y) { continue; }
   let tap=home+uint2(dx,dy);
   if (any(tap>=dims)) { continue; }
   let raw=half_sky[tap];
   let meta=unpackHalf2(raw.y);
   if (meta.y<0.) { continue; }
   let code=uint(meta.y*.5);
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
    // Require the two directions to fit the narrower GGX slope
    // (tan(theta) = alpha), allowing for octahedral roundoff.
    let slope=min(meta.x,sky.w);
    let alignment=min(.999,rsqrt(1.+slope*slope));
    if (dot(octahedral_decode(unpackHalf2(raw.x)),sky.xyz)>=alignment && abs(meta.x-sky.w)<=.15) {
     visibility+=weight*(meta.y-2.*float(code));
     spec_sum+=weight*float3(unpackHalf2(raw.z),unpackHalf2(raw.w).x);
     compatible+=weight;
    }
   }
   support+=weight;
  }
  if (support>.01) {
   let bounce=sum/support;
   if (!need_sky) {
    return GiTransport(bounce,float3(0.),1.);
   }
   if (compatible>.01) {
    return GiTransport(bounce,spec_sum/compatible,saturate(visibility/compatible));
   }
   if (gi_coverage(world)==0.) { return GiTransport(bounce,float3(0.),1.); }
   let s=voxel_sky(dynamic_gi_atlas,linear_sampler,frame.dynamic_gi,world,geometry,sky);
   return GiTransport(bounce,s.rgb,s.a);
  }
 }
 return gi_transport_sky(world,geometry,base,sky,need_sky);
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
