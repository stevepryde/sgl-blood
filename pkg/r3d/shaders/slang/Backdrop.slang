// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Fog.slang"
#include "DynamicGi.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "BindUnlit.slang"
#include "ProbeSampling.slang"
#include "Environment.slang"
#include <sgl/fullscreen.slang>
#include "Gbuffer.slang"
#include <sgl/color_space.slang>
#include "SkyBruneton.slang"
#include "Sky.slang"
#include "SkyRadiance.slang"

struct Backdrop {
 float4 clip : SV_Position;
 float2 uv : TEXCOORD0;
};
[shader("vertex")]
Backdrop backdrop_vs(uint id : SV_VertexID) {
 Backdrop o = {};
 let p=fullscreen_corner(id);
 o.clip=fullscreen_position(p);
 o.uv=p;
 return o;
}
// Each directional light's disc toward ray_dir_ws, through the air, where the
// planet does not hide it: Bevy 9d120361303727a66b62f31f0d053793af62417a
// crates/bevy_pbr/src/atmosphere/functions.wesl's sample_sun_radiance (MIT OR
// Apache-2.0, ../../LICENSE-bevy.txt), its antialiased edge and its ground
// test. The CPU packs each disc's radiance, the light's colour times its
// illuminance times the air's transmittance toward it over the disc's solid
// angle (`view::frame_uniform`), so the backdrop needs no transmittance
// table; an absent or off light's disc is black.
float3 sample_sun_radiance(float3 ray_dir_ws) {
 let r=frame.sky_camera_radius;
 let mu_view=ray_dir_ws.y;
 let shadow_factor=float(!ray_intersects_ground(r,mu_view));
 var sun_radiance=float3(0.);
 for (var light_i=0u;light_i<FRAME_DIRECTIONAL_LIGHTS;light_i++) {
  let disc=frame.sky_discs[light_i];
  // Any nonzero length; an off light's zero direction stays zero.
  let toward=frame.directional_lights[light_i].direction_flags.xyz;
  let direction_to_light=toward*rsqrt(max(dot(toward,toward),1e-30));
  let neg_LdotV=dot(direction_to_light,ray_dir_ws);
  let angle_to_sun=fast_acos(clamp(neg_LdotV,-1.,1.));
  let w=max(0.5*fwidth(angle_to_sun),1e-6);
  let factor=1.-smoothstep(disc.a-w,disc.a+w,angle_to_sun);
  sun_radiance+=disc.rgb*factor*shadow_factor;
 }
 return sun_radiance;
}
// The procedural sky (FRAME_BACKDROP_SKY) toward direction: the sky stage's
// sky-view table, which backdrop_map holds, from the camera's radius, plus
// the lights' discs (Bevy's render_sky.wesl, its sky branch). No yaw turns
// it. A custom layer shades the sky before adding the lights' discs.
// Scene colour is scene-referred, so Bevy's view.exposure factor goes.
float3 sky_backdrop(float3 direction) {
 let inscattering=sample_sky_view_lut(backdrop_map,environment_sampler,frame.sky_camera_radius,direction);
 return sky_radiance(inscattering,direction)+sample_sun_radiance(direction);
}
float4 backdrop_color(Backdrop i) {
 let world=mul(float4(i.uv*2.-float2(1.),1.,1.), view.inverse_view_projection);
 let direction=normalize(world.xyz/world.w-view.eye_mip_bias.xyz);
 // Probe captures record the sky that reflections fall back to beyond the
 // probes (source completion's prefiltered sky at the reflection yaw and
 // intensity), not the camera's backdrop, so the two agree where they blend.
 if ((view.flags&VIEW_PROBE_CAPTURE)!=0u) {
  let d=pmrem_direction(direction,frame.reflection_yaw);
  return float4(pmrem_sample(environment_map,environment_sampler,d,0.)*frame.reflection_intensity,1.);
 }
 if ((frame.flags&FRAME_BACKDROP_COLOR)!=0u) {
  return float4(frame.backdrop_color_intensity.xyz,1.);
 }
 if ((frame.flags&FRAME_BACKDROP_SKY)!=0u) {
  return finite_scene_color(float4(sky_backdrop(direction)*frame.backdrop_brightness,1.));
 }
 let uv=panorama_uv(direction,frame.mist_dense_yaw.w);
 return float4(backdrop_map.SampleLevel(environment_sampler, uv, 0.).rgb*frame.backdrop_brightness,1.);
}
// Background at infinity moves with the camera's rotation only (Diligent's
// EnvMap.psh GetMotionVector, Bevy's background motion vectors), and with
// the panorama's own turn: its direction through this camera, and the
// direction the same point of the panorama lay in through the last frame's,
// encoded as geometry's motion is. The panorama turning from
// previous_backdrop_yaw to backdrop_yaw (panorama_uv's rotation about +Y)
// carries what shows in a direction now from that direction turned by
// previous_backdrop_yaw - backdrop_yaw, as an object's previous model
// matrix carries its vertices (neither upstream turns its environment in
// the motion). A procedural sky is not turned: its yaw is 0 in both frames.
// A projection that gives the direction no positive w (an orthographic
// camera's is 0) cannot place it on screen; the backdrop then records no
// motion.
float2 sky_motion(Backdrop i) {
 let world=mul(float4(i.uv*2.-float2(1.),1.,1.), view.inverse_view_projection);
 let direction=world.xyz/world.w-view.eye_mip_bias.xyz;
 let current=mul(float4(direction,0.), view.stable_view_projection);
 if (current.w<=0.) {
  return float2(0.);
 }
 let turn=frame.previous_backdrop_yaw-frame.mist_dense_yaw.w;
 let c=cos(turn);
 let s=sin(turn);
 let was=float3(c*direction.x+s*direction.z,direction.y,c*direction.z-s*direction.x);
 let previous=mul(float4(was,0.), view.previous_view_projection);
 return gbuffer_encode_motion(current,previous);
}
// The backdrop's colour (and motion in camera passes) at the locations of
// the pass it is drawn in, after that pass's surfaces, where they left the
// cleared far depth (stages/opaque/backdrop.rs): a probe capture face's,
// lit colour alone; the lighting pass's, lit colour, its ambient light,
// motion and source identity; the fused pass's, the G-buffer's with lit
// colour at 4. The others it leaves cleared.
[shader("fragment")]
float4 backdrop_fs(Backdrop i) : SV_Target0 {
 return backdrop_color(i);
}
// Slang packs SPIR-V outputs consecutively unless the gaps are explicit.
#ifdef SGL_NATIVE_SPIRV
#define BACKDROP_SLOT(i) [[vk::location(i)]]
#else
#define BACKDROP_SLOT(i)
#endif
struct BackdropLightingOutput {
 BACKDROP_SLOT(0) float4 color : SV_Target0;
 BACKDROP_SLOT(2) float4 motion : SV_Target2;
};
[shader("fragment")]
BackdropLightingOutput backdrop_lighting_fs(Backdrop i) {
 return BackdropLightingOutput(backdrop_color(i),float4(sky_motion(i),0.,0.));
}
struct BackdropFusedOutput {
 BACKDROP_SLOT(2) float4 motion : SV_Target2;
 BACKDROP_SLOT(4) float4 color : SV_Target4;
};
[shader("fragment")]
BackdropFusedOutput backdrop_fused_fs(Backdrop i) {
 return BackdropFusedOutput(float4(sky_motion(i),0.,0.),backdrop_color(i));
}
