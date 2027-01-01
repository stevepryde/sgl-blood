// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/fullscreen.slang>
#include <sgl/color_space.slang>
#include <sgl/pmrem.slang>
#include <sgl/sky_model.slang>
#include <sgl/sky_radiance.slang>
#include <sgl/packing.slang>

struct SkyBackdropUniform {
    float4x4 inverse_view_projection;
    float4x4 stable_view_projection;
    float4x4 previous_view_projection;
    float4 eye_radius;
    float4 color_brightness;
    float4 light_dirs[2];
    float4 light_discs[2];
    uint mode;
    float yaw;
    float previous_yaw;
    uint _pad;
};
[[vk::binding(0,0)]] ConstantBuffer<SkyBackdropUniform> sky_frame;
[[vk::binding(1,0)]] Texture2D<float4> backdrop_lut;
[[vk::binding(2,0)]] SamplerState backdrop_sampler;

struct Backdrop { float4 clip : SV_Position; float2 uv : TEXCOORD0; };
[shader("vertex")]
Backdrop sky_backdrop_vs(uint id : SV_VertexID) {
    let p = fullscreen_corner(id);
    return Backdrop(fullscreen_position(p),p);
}
float3 sky_ray(Backdrop i) {
    let world = mul(float4(i.uv*2.-float2(1.),1.,1.),sky_frame.inverse_view_projection);
    return world.xyz/world.w-sky_frame.eye_radius.xyz;
}
float4 sky_color(Backdrop i) {
    if (sky_frame.mode == 0u) { return float4(sky_frame.color_brightness.xyz,1.); }
    let d = normalize(sky_ray(i));
    let brightness = sky_frame.color_brightness.w;
    if (sky_frame.mode == 1u) {
        let r = sky_frame.eye_radius.w;
        let sky = sample_sky_view_lut(backdrop_lut,backdrop_sampler,r,d);
        let sun = sample_sun_disc_radiance(d,r,sky_frame.light_dirs,sky_frame.light_discs);
        return finite_scene_color(float4((sky_radiance(sky,d)+sun)*brightness,1.));
    }
    return float4(backdrop_lut.SampleLevel(backdrop_sampler,panorama_uv(d,sky_frame.yaw),0.).rgb*brightness,1.);
}
float2 sky_velocity(Backdrop i) {
    let d = sky_ray(i);
    let cur = mul(float4(d,0.),sky_frame.stable_view_projection);
    if (cur.w <= 0.) { return float2(0.); }
    let turn = sky_frame.previous_yaw-sky_frame.yaw;
    let c = cos(turn);
    let s = sin(turn);
    let was = float3(c*d.x+s*d.z,d.y,c*d.z-s*d.x);
    let prev = mul(float4(was,0.),sky_frame.previous_view_projection);
    return sgl_encode_motion_clip(cur,prev);
}
[shader("fragment")]
float4 sky_backdrop_fs(Backdrop i) : SV_Target0 { return sky_color(i); }
struct BackdropMotion { float4 color : SV_Target0; float4 motion : SV_Target1; };
[shader("fragment")]
BackdropMotion sky_backdrop_motion_fs(Backdrop i) {
    return BackdropMotion(sky_color(i),float4(sky_velocity(i),0.,0.));
}
