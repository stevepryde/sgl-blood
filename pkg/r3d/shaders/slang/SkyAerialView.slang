// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "SkyBruneton.slang"
#include "Sky.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "SkyCommon.slang"

// The aerial volume: Bevy 9d120361303727a66b62f31f0d053793af62417a
// crates/bevy_pbr/src/atmosphere/aerial_view_lut.wesl (MIT OR Apache-2.0,
// ../../LICENSE-bevy.txt), Hillaire 2020's camera volume: over the camera's
// frustum, AERIAL_SIDE columns across and down and AERIAL_SLICES deep, each
// texel what lies between the camera and its slice's end along its
// column's view ray, marched through the medium with
// common.wgsl's sample_local_inscattering (the lights above the air, through
// the transmittance and multiple-scattering tables). The fog's integration
// composes it into the frame's one fog volume. Departures from Bevy, each for
// the reason given:
// 1. Slices spaced by the square, as Wicked Engine 4323a33 spaces its camera
//    volume (shading/sky.wgsl aerial_slice_distance), not linearly: the first
//    ends 31.25 m out instead of 1 km, where near haze is decided.
// 2. Linear radiance (rgb), not its logarithm: the reader interpolates the
//    same data either way, and the squared slices already concentrate them
//    where the radiance changes fastest.
// 3. The mean of the three channels' transmittance in alpha, as Bevy's own
//    path without dual-source blending and Wicked's camera volume
//    (skyAtmosphere_cameraVolumeLutCS.hlsl) keep it: the encoding of the
//    fog's integrated volume, which composes the two. Bevy's native path
//    blends RGB transmittance in a full-screen pass blended surfaces never
//    see.
// 4. March distances are multiplied by the game's strength
//    (Sky::aerial_perspective), positions and steps alike: distance
//    scaling, so a small world reads as a large one, the air at each sample
//    as far away and as high as the scaled distance puts it (the practice
//    of Unreal's documented Aerial Perspective View Distance Scale). This
//    departs from Wicked Engine 4323a33's aerialPerspectiveScale, which
//    multiplies only each step's optical depth (skyAtmosphere.hlsli 650)
//    at unscaled positions, so its strength thickens the air at the
//    camera's height rather than reaching farther through the atmosphere.
// 5. The rays are the fog's froxel columns' (shading/fog.wgsl
//    fog_froxel_view_position), from the unjittered projection, so the
//    integration reads each column's own ray. The signed eye altitude
//    belongs to this camera, even when it borrows another sky view.
// 6. The step count is the named cap AERIAL_SLICE_SAMPLES and the light
//    loops FRAME_DIRECTIONAL_LIGHTS (AR-12).

// Bevy's aerial_view_lut_samples: the march's steps a slice, its inner
// loop's cap.
static const uint AERIAL_SLICE_SAMPLES=10u;

// The camera the volume lies over: its view to world, and its unjittered
// projection as shading::fog::froxel_projection packs it; the game's
// strength, Sky::aerial_perspective.
struct SkyAerial {
 float4x4 world_from_view;
 float4 projection;
 float strength;
 float eye_height;
};
[[vk::binding(9, 0)]] ConstantBuffer<SkyAerial> aerial;
[[vk::binding(10, 0)]] [format("rgba16f")] WTexture3D<float4> aerial_view_lut_out;

// Integrate all slices of a ray concurrently. Each slice returns emitted
// radiance and RGB transmittance; compose those pairs front to back.
groupshared float3 slice_light[AERIAL_SLICES];
groupshared float3 slice_transmission[AERIAL_SLICES];

[shader("compute")]
[numthreads(AERIAL_SLICES,1,1)]
void aerial_view_lut_main(uint3 group : SV_GroupID, uint slice_i : SV_GroupIndex) {
 let column=group.xy;
 let uv=(float2(column)+.5)/float(AERIAL_SIDE);
 let view_ray=fog_froxel_view_position(aerial.projection,fog_froxel_ndc(uv),1.);
 let ray_dir=normalize((mul(float4(view_ray,0.), aerial.world_from_view)).xyz);
 let start=aerial_slice_distance(float(slice_i)-1.);
 let end=aerial_slice_distance(float(slice_i));
 // Continue the reference march from the preceding slice's last sample.
 let prev_start=aerial_slice_distance(float(slice_i)-2.);
 let last=(float(AERIAL_SLICE_SAMPLES-1)+SKY_MIDPOINT_RATIO)/float(AERIAL_SLICE_SAMPLES);
 var prev_t=select(slice_i>0u,lerp(prev_start,start,last)*aerial.strength,0.);
 var total_inscattering=float3(0.);
 var throughput=float3(1.);
 for (var step_i=0u;step_i<AERIAL_SLICE_SAMPLES;step_i++) {
  let t_i=lerp(start,end,(float(step_i)+SKY_MIDPOINT_RATIO)/float(AERIAL_SLICE_SAMPLES))*aerial.strength;
  let dt=t_i-prev_t;
  prev_t=t_i;
  // A reflected eye can start underground. Clamp only the sample, so
  // removing the virtual segment in fog leaves the correct altitude.
  let offset=ray_dir*t_i;
  let height=max(0.,aerial.eye_height+offset.y);
  let sample_pos=float3(offset.x,SKY_GROUND_RADIUS+height,offset.z);
  let local_r=length(sample_pos);
  let medium=sample_medium(density_scales(),local_r);
  let sample_optical_depth=medium.extinction*dt;
  let sample_transmittance=exp(-sample_optical_depth);
  // One segment of the integral.
  let inscattering=sample_local_inscattering(medium,ray_dir,sample_pos);
  // Analytical integration of the single scattering term in the radiance
  // transfer equation.
  let s_int=(inscattering-inscattering*sample_transmittance)/max(medium.extinction,SKY_MIN_EXTINCTION);
  total_inscattering+=throughput*s_int;
  throughput*=sample_transmittance;
  if (all(throughput<float3(0.001))) {
   break;
  }
 }
 slice_light[slice_i]=total_inscattering;
 slice_transmission[slice_i]=throughput;
 GroupMemoryBarrierWithGroupSync();

 var sum=float3(0.);
 var weight=float3(1.);
 for (var j=0u;j<=slice_i;j++) {
  sum+=weight*slice_light[j];
  weight*=slice_transmission[j];
 }
 aerial_view_lut_out.Store(uint3(column,slice_i),float4(sum,dot(weight,float3(1./3.))));
}
