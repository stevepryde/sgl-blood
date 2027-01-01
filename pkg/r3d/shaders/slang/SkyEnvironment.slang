// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "SkyBruneton.slang"
#include "Sky.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "PrimarySun.slang"

#include "Uniforms.slang"
#include "SkyCommon.slang"
#include "SkyRadiance.slang"
#include "ProbeSampling.slang"
#include "PmremFilter.slang"

// The sky's environment atlas (the architecture's Sky): Three r185's PMREM
// atlas (CubeUV) for a cube of 128 texels, which the environment resolver
// binds wherever a map's atlas is. The capture fills its sharp level with the
// sky-view table toward each texel's direction, as Bevy
// 9d120361303727a66b62f31f0d053793af62417a
// crates/bevy_pbr/src/atmosphere/environment.wesl (MIT OR Apache-2.0,
// ../../LICENSE-bevy.txt) fills its cube: no light's disc, whose reflection is
// each light's own highlight. The filter writes one step of the rest, Three's
// GGX filter from the level before (shading/pmrem_filter.wgsl), into the
// scratch atlas, which the stage copies back. Departures from Bevy: the
// target is the atlas, not a cube, and directions go from the atlas's to the
// world's through pmrem_direction.

// One step of the atlas's cycle: the level it writes (its face size and the
// texel at its face 0's corner), its first face, and for the filter the
// roughness and the mip it reads the level before at.
struct SkyEnvironmentStep {
 uint2 origin;
 uint size;
 uint first_face;
 float roughness;
 float mip_in;
};
[[vk::binding(5, 0)]] ConstantBuffer<SkyEnvironmentStep> sky_env_step;
[[vk::binding(6, 0)]] Texture2D<float4> sky_view_lut_in;
[[vk::binding(7, 0)]] Texture2DArray<float4> atlas_in;
[[vk::binding(9, 0)]] RWStructuredBuffer<float4> sky_axes;
[[vk::binding(8, 0)]] [format("rgba16f")] WTexture2D<float4> atlas_out;

// The texel `id` writes, and its atlas direction: x and y across a face, z
// the face from the step's first.
struct StepTexel {
 uint2 texel;
 float3 direction;
};
StepTexel step_texel(uint3 id) {
 let face=sky_env_step.first_face+id.z;
 let corner=sky_env_step.origin+uint2(face%3u,face/3u)*sky_env_step.size;
 return StepTexel(corner+id.xy,pmrem_texel_direction(id.xy,face,sky_env_step.size));
}

[shader("compute")]
[numthreads(8,8,1)]
void sky_environment_capture(uint3 id : SV_DispatchThreadID,uint3 grid : SV_GroupThreadID) {
#ifdef SGL_NATIVE_SPIRV
 grid=dispatch_grid();
#endif
 // A separate one-group dispatch integrates the current LUT and layer,
 // independent of the sharp capture and its multi-frame filter schedule.
 if (grid.x==1u) {
  if (id.y!=0u || id.x>=6u) { return; }
  var axis=float3(0.);
  axis[id.x/2u]=select(id.x%2u!=0u, -1., 1.);
  var sum=float4(0.);
  // Equal-area Fibonacci quadrature. Normalize the sampled cosine sum
  // so a constant environment remains constant at every orientation.
  const uint SKY_SAMPLES=256u;
  for(var i=0u;i<SKY_SAMPLES;i++){
   let y=1.-2.*(float(i)+.5)/float(SKY_SAMPLES);
   let r=sqrt(max(0.,1.-y*y));
   let a=float(i)*2.39996323;
   let d=float3(r*cos(a),y,r*sin(a));
   let w=max(0.,dot(axis,d));
   if (w>0.) {
    let ins=sample_sky_view_lut(sky_view_lut_in,sky_lut_sampler,sky.camera_radius,d);
    sum+=float4(sky_radiance(ins,d),1.)*w;
   }
  }
  sky_axes[id.x]=float4(sum.rgb/sum.a,1.);
  return;
 }
 if (any(id.xy>=uint2(sky_env_step.size))) {
  return;
 }
 let t=step_texel(id);
 let direction=pmrem_direction(t.direction,0.);
 // The same radiance as the full-resolution backdrop before sun discs.
 let inscattering=sample_sky_view_lut(sky_view_lut_in,sky_lut_sampler,sky.camera_radius,direction);
 atlas_out.Store(t.texel, float4(sky_radiance(inscattering,direction),1.));
}

[shader("compute")]
[numthreads(8,8,1)]
void sky_environment_filter(uint3 id : SV_DispatchThreadID) {
 if (any(id.xy>=uint2(sky_env_step.size))) {
  return;
 }
 let t=step_texel(id);
 let filtered=pmrem_ggx_filter(atlas_in,sky_lut_sampler,t.direction,sky_env_step.roughness,sky_env_step.mip_in);
 atlas_out.Store(t.texel, float4(filtered,1.));
}
