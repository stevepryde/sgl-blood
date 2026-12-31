// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "VolumetricFog.slang"

// Godot 4.7.2-stable ed1daf0bf001b61586d9930840f2f1394092c079,
// servers/rendering/renderer_rd/shaders/environment/volumetric_fog.glsl
// (local UVW), volumetric_fog_process.glsl (MODE_DENSITY source) and
// scene/resources/3d/fog_material.cpp (density modulation), MIT,
// ../../LICENSE-godot.txt. D-232: one linear RGBA sample, independent
// emission per metre, no fixed-point atomics or temporal lag. Integrate
// the part of each step inside the box, including sub-slice volumes.
static const uint FOG_FIELDS=5u;
struct LocalField {
 FogVolumeRecord volume;
 uint3 first;
 uint count;
 uint3 last;
 float3 emission;
 float4 uvw_offset;
};
[[vk::binding(0, 2)]] ConstantBuffer<LocalField[FOG_FIELDS]> fields;
[[vk::binding(1, 2)]] Texture3D<float4> field0;
[[vk::binding(2, 2)]] Texture3D<float4> field1;
[[vk::binding(3, 2)]] Texture3D<float4> field2;
[[vk::binding(4, 2)]] Texture3D<float4> field3;
[[vk::binding(5, 2)]] Texture3D<float4> field4;
[[vk::binding(6, 2)]] SamplerState field_repeat;

float4 sample_volume(Texture3D<float4> tex,float3 uvw,float3 shift) {
 if (all(shift==float3(0.))) {
  return tex.SampleLevel(history_sampler,uvw,0.);
 }
 // Restrict stationary axes to the end texel centres. Moving axes
 // interpolate across the tile boundary in the hardware sampler.
 let half_texel=.5/float3(textureDimensions(tex));
 let edge=clamp(uvw,half_texel,1.-half_texel);
 return tex.SampleLevel(field_repeat,select(shift==float3(0.),edge,uvw+shift),0.);
}

// Ordinary bindings work on WebGPU without texture binding arrays.
float4 field_sample(uint i,float3 uvw,float3 shift) {
 switch (i) {
  case 0u: { return sample_volume(field0,uvw,shift); }
  case 1u: { return sample_volume(field1,uvw,shift); }
  case 2u: { return sample_volume(field2,uvw,shift); }
  case 3u: { return sample_volume(field3,uvw,shift); }
  default: { return sample_volume(field4,uvw,shift); }
 }
}

// Group 1 is the ordinary injection group with parity reversed. Read
// this frame's ordinary result and bounds, write the consumed predecessor.
// No field sample or lighting outside its box or beyond visible depth.
[shader("compute")]
[numthreads(4,4,4)]
void inject_fields(uint3 id : SV_DispatchThreadID) {
 if (any(id>=froxels.size)) {
  return;
 }
 let base=previous_scattering[id];
 if (id.z>=(previous_bounds[id.xy].r>>16u)) {
  scattering.Store(id, base);
  return;
 }
 // Most of a sparse plume's grid needs only the ordinary copy. Find
 // candidates before reconstructing the ray or loading any matrices.
 var mask=0u;
 let count=min(fields[0].count,FOG_FIELDS);
 for(var i=0u;i<count;i++) {
  if (all(id>=fields[i].first) && all(id<=fields[i].last)) {
   mask|=1u<<i;
  }
 }
 if (mask==0u) {
  scattering.Store(id, base);
  return;
 }
 let size=float3(froxels.size);
 let offset=fog_sample_offset(false);
 let unit=(float3(id)+float3(offset.xy,.5))/size;
 let ray=(mul(float4(froxel_view_position(fog_froxel_ndc(unit.xy),1.),0.), froxels.world_from_view)).xyz;
 let eye=froxels.world_from_view[3].xyz;
 let z0=fog_slice_depth(max(0.,unit.z-1./size.z),froxels.length);
 // Bound 12 is the consumed history map, now the nearest opaque
 // endpoint of all readers. Integrate multiplies by the distance between
 // slice centres, so dividing by that same step conserves energy across
 // mixed wall/sky columns while the final slice still reaches Fog::length.
 let endpoint=asfloat(froxel_bounds[id.xy].r);
 let integrate_end=fog_slice_depth(unit.z,froxels.length);
 let step_end=select(id.z+1u==froxels.size.z, froxels.length, integrate_end);
 let z1=min(endpoint,step_end);
 let visible_step=integrate_end-z0;
 var start=z0;
 if (fog_has_plane(froxels.medium_plane)) {
  start=max(start,fog_medium_begins(eye,normalize(ray),froxels.medium_plane)/length(ray));
 }
 var density=0.;
 var scatter=float3(0.);
 var emission=float3(0.);
 // The two successive walks make at most 2 * FOG_FIELDS iterations
 // (all five bound textures twice). Exhaustion ignores excess bits.
 for(var n=0u;n<FOG_FIELDS;n++) {
  if (mask==0u || start>=z1) {
   break;
  }
  let i=firstbitlow(mask);
  mask&=mask-1u;
  let box=fields[i].volume;
  let origin=(mul(float4(eye,1.), box.local_from_world)).xyz;
  let direction=(mul(float4(ray,0.), box.local_from_world)).xyz;
  let parallel=direction==float3(0.);
  if (any(parallel & (abs(origin)>box.half_size))) {
   continue;
  }
  let d=select(parallel, float3(1.), direction);
  let a=(-box.half_size-origin)/d;
  let b=(box.half_size-origin)/d;
  let lo=select(parallel, float3(start), min(a,b));
  let hi=select(parallel, float3(z1), max(a,b));
  let enter=max(start,max(lo.x,max(lo.y,lo.z)));
  let leave=min(z1,min(hi.x,min(hi.y,hi.z)));
  if (leave<=enter) {
   continue;
  }
  let local=origin+direction*lerp(enter,leave,offset.z);
  let uvw=local/(2.*box.half_size)+float3(.5);
  var weight=(leave-enter)/visible_step;
  if (box.edge_fade>0.) {
   let face=box.half_size-abs(local);
   let side=min(box.half_size.x,min(box.half_size.y,box.half_size.z));
   weight*=pow(clamp(min(face.x,min(face.y,face.z))/side,0.,1.),box.edge_fade);
  }
  let shift=fields[i].uvw_offset.xyz;
  let sampleValue=field_sample(i,uvw,shift);
  if (!all_finite(sampleValue)) {
   continue;
  }
  let medium=max(sampleValue,float4(0.))*weight;
  let added=medium.a*box.density;
  density+=added;
  scatter+=added*box.albedo;
  emission+=medium.rgb*fields[i].emission;
 }
 if (any(scatter>float3(0.))) {
  let n0=fog_froxel_ndc(float2(id.xy)/size.xy)+froxels.projection.zw;
  let n1=fog_froxel_ndc(float2(id.xy+uint2(1u))/size.xy)+froxels.projection.zw;
  let light=froxel_light(eye+ray*z1,normalize(ray),unit.xy*froxels.render_size,unit,n0,n1,z0,z1,fog_ambient()*froxels.ambient);
  emission+=light*scatter;
 }
 let combined=base+float4(emission,density);
 scattering.Store(id, select(all_finite(combined), min(combined,float4(65504.)), base));
}
