// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Copyright (c) 2017 Eric Bruneton
// All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
// 3. Neither the name of the copyright holders nor the names of its
//    contributors may be used to endorse or promote products derived from
//    this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.
//
// Precomputed Atmospheric Scattering
// Copyright (c) 2008 INRIA
// All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
// 3. Neither the name of the copyright holders nor the names of its
//    contributors may be used to endorse or promote products derived from
//    this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.
//
// Bruneton and Neyret's transmittance mapping and ray-sphere distances
// (ebruneton/precomputed_atmospheric_scattering, BSD-3-Clause, notice above
// and in ../../LICENSE-bruneton.txt), as Bevy 9d12036 carries them in
// crates/bevy_pbr/src/atmosphere/bruneton_functions.wesl (MIT OR
// Apache-2.0, ../../LICENSE-bevy.txt).

// Y-up sky, azimuth atan2(x,-z). Hillaire mapping and aerial perspective.
// ../../LICENSE-filament.txt, ../../LICENSE-wicked.txt
static const float SGL_EARTH_GROUND_RADIUS=6360000.0;
static const float SGL_EARTH_TOP_RADIUS=6460000.0;
static const float2 SGL_SKY_TRANSMITTANCE_SIZE=float2(256,128);
static const float2 SGL_SKY_VIEW_SIZE=float2(400,200);
static const float SGL_AERIAL_SLICES=32.0;
static const float SGL_AERIAL_REACH=32000.0;
static const float SGL_SKY_PI=3.141592653589793;
// 2π
static const float SGL_SKY_PI_2=6.283185307179586;
// π/2
static const float SGL_SKY_HALF_PI=1.57079632679;
// 1 / (2π)
static const float SGL_SKY_FRAC_2_PI=0.15915494309;

float sgl_distance_to_top_atmosphere(float r,float mu,float top_radius=SGL_EARTH_TOP_RADIUS) {
    return max(-r*mu+sqrt(max(r*r*(mu*mu-1.0)+top_radius*top_radius,0.0)),0.0);
}
bool sgl_ray_intersects_ground(float r,float mu,float ground_radius=SGL_EARTH_GROUND_RADIUS) {
    return mu<0.0 && r*r*(mu*mu-1.0)+ground_radius*ground_radius>=0.0;
}
float2 sgl_transmittance_r_mu_to_uv(float r,float mu,float ground_radius=SGL_EARTH_GROUND_RADIUS,float top_radius=SGL_EARTH_TOP_RADIUS) {
    let H=sqrt(top_radius*top_radius-ground_radius*ground_radius);
    let rho=sqrt(max(r*r-ground_radius*ground_radius,0.0));
    let d=sgl_distance_to_top_atmosphere(r,mu,top_radius);
    let d_min=max(top_radius-r,0.0);
    return saturate(float2((d-d_min)/max(rho+H-d_min,1e-6),rho/H));
}
float2 sgl_transmittance_uv_to_r_mu(float2 uv,float ground_radius=SGL_EARTH_GROUND_RADIUS,float top_radius=SGL_EARTH_TOP_RADIUS) {
 // Distance to top atmosphere boundary for a horizontal ray at ground level.
 let H=sqrt(top_radius*top_radius-ground_radius*ground_radius);
 // Distance to the horizon, from which we can compute r.
 let rho=H*uv.y;
 let r=sqrt(rho*rho+ground_radius*ground_radius);
 // Distance to the top atmosphere boundary for the ray (r,mu), and its minimum
 // and maximum values over all mu, obtained for (r,1) and (r,mu_horizon), from
 // which we can recover mu.
 let d_min=top_radius-r;
 let d_max=rho+H;
 let d=d_min+uv.x*(d_max-d_min);
 float mu = {};
 if (d<=0.) {
  mu=1.;
 } else {
  mu=(H*H-rho*rho-d*d)/(2.*r*d);
 }
 mu=clamp(mu,-1.,1.);
 return float2(r,mu);
}

float sgl_fast_acos_4(float x) {
 let x1=min(abs(x),1.0);
 let x2=x1*x1;
 let x3=x2*x1;
 float s = {};
 s=-0.2121144*x1+1.5707288;
 s=0.0742610*x2+s;
 s=-0.0187293*x3+s;
 s=sqrt(1.-x1)*s;
 // acos function mirroring
 return select(x>=0., s, SGL_SKY_PI-s);
}
float sgl_fast_atan2(float y,float x) {
 var t0=max(abs(x),abs(y));
 var t1=min(abs(x),abs(y));
 if (t0<=0.0) return 0.0;
 var t3=t1/t0;
 var t4=t3*t3;
 t0=0.0872929;
 t0=t0*t4-0.301895;
 t0=t0*t4+1.;
 t3=t0*t3;
 t3=select(abs(y)>abs(x), (0.5*SGL_SKY_PI)-t3, t3);
 t3=select(x<0., SGL_SKY_PI-t3, t3);
 t3=select(y>0., t3, -t3);
 return t3;
}

// LUT UV PARAMETERIZATIONS
float2 sgl_unit_to_sub_uvs(float2 val,float2 resolution) {
 return (val+0.5/resolution)*(resolution/(resolution+1.));
}
float2 sgl_sub_uvs_to_unit(float2 val,float2 resolution) {
 return (val-0.5/resolution)*(resolution/(resolution-1.));
}
float2 sgl_sky_view_r_mu_azimuth_to_uv(float r,float mu,float azimuth,float2 lut_size=SGL_SKY_VIEW_SIZE,float ground_radius=SGL_EARTH_GROUND_RADIUS) {
 r=max(r,ground_radius);
 let u=(azimuth*SGL_SKY_FRAC_2_PI)+0.5;
 let v_horizon=sqrt(max(r*r-ground_radius*ground_radius,0.0));
 let cos_beta=v_horizon/r;
 // fast_acos_4 for better precision at small angles, against artifacts at
 // the horizon.
 let beta=sgl_fast_acos_4(cos_beta);
 let horizon_zenith=SGL_SKY_PI-beta;
 let view_zenith=sgl_fast_acos_4(mu);
 // A non-linear transformation compresses more texels near the horizon,
 // where high-frequency details matter most: l is latitude in [-π/2, π/2]
 // and v is texture coordinate in [0,1].
 let l=view_zenith-horizon_zenith;
 let abs_l=abs(l);
 let v=0.5+0.5*sign(l)*sqrt(abs_l/SGL_SKY_HALF_PI);
 return sgl_unit_to_sub_uvs(float2(u,v),lut_size);
}
float2 sgl_sky_view_uv_to_zenith_azimuth(float r,float2 uv,float2 lut_size=SGL_SKY_VIEW_SIZE,float ground_radius=SGL_EARTH_GROUND_RADIUS) {
 r=max(r,ground_radius);
 let adj_uv=sgl_sub_uvs_to_unit(float2(uv.x,1.-uv.y),lut_size);
 let azimuth=(adj_uv.x-0.5)*SGL_SKY_PI_2;
 // Horizon parameters
 let v_horizon=sqrt(max(r*r-ground_radius*ground_radius,0.0));
 let cos_beta=v_horizon/r;
 let beta=sgl_fast_acos_4(cos_beta);
 let horizon_zenith=SGL_SKY_PI-beta;
 // Inverse of the horizon-detail mapping, recovering the latitude from the
 // texture coordinate.
 let t=abs(2.*(adj_uv.y-0.5));
 let l=sign(adj_uv.y-0.5)*SGL_SKY_HALF_PI*t*t;
 return float2(horizon_zenith-l,azimuth);
}

// LUT SAMPLING
float3 sgl_sample_transmittance_lut(Texture2D<float4> lut,SamplerState lut_sampler,float r,float mu,float ground_radius=SGL_EARTH_GROUND_RADIUS,float top_radius=SGL_EARTH_TOP_RADIUS) {
 let uv=sgl_transmittance_r_mu_to_uv(r,mu,ground_radius,top_radius);
 return lut.SampleLevel(lut_sampler, uv, 0.).rgb;
}
float3 sgl_sample_sky_view_lut(Texture2D<float4> lut,SamplerState lut_sampler,float r,float3 ray_dir,float2 lut_size=SGL_SKY_VIEW_SIZE,float ground_radius=SGL_EARTH_GROUND_RADIUS) {
 let mu=ray_dir.y;
 let azimuth=sgl_fast_atan2(ray_dir.x,-ray_dir.z);
 let uv=sgl_sky_view_r_mu_azimuth_to_uv(r,mu,azimuth,lut_size,ground_radius);
 return lut.SampleLevel(lut_sampler, uv, 0.).rgb;
}

float sgl_aerial_slice_distance(float slice,float slices=SGL_AERIAL_SLICES,float max_reach=SGL_AERIAL_REACH) {
    let t=(slice+1.0)/slices;
    return max_reach*t*t;
}
float4 sgl_sample_aerial_perspective_lut(Texture3D<float4> volume,SamplerState samp,float2 screen_uv,float distance_m,
                                        float slices=SGL_AERIAL_SLICES,float max_reach=SGL_AERIAL_REACH) {
    let w=sqrt(max(distance_m,0.0)/max_reach)-0.5/slices;
    let fade=saturate(distance_m/sgl_aerial_slice_distance(0.0,slices,max_reach));
    let air=volume.SampleLevel(samp,float3(screen_uv,w),0.0);
    return float4(air.rgb*fade,lerp(1.0,air.a,fade));
}
float4 sgl_exponential_height_fog(
    float3 ray_origin, float3 ray_dir, float distance_m,
    float base_density, float height_falloff, float base_height, float start_distance,
    float3 fog_color, float3 sun_inscatter_color = float3(0.0),
    float3 toward_sun = float3(0.0, 1.0, 0.0), float sun_exponent = 8.0
) {
    let start_d = max(start_distance, 0.0);
    let span = clamp(distance_m - start_d, 0.0, 1e12);
    if (span <= 0.0 || base_density <= 0.0) {
        return float4(0.0, 0.0, 0.0, 1.0);
    }
    let k = max(height_falloff, 0.0);
    let y_start = ray_origin.y + ray_dir.y * start_d;
    let a = k * (y_start - base_height);
    let b = a + k * ray_dir.y * span;
    let min_ab = min(a, b);
    let delta = abs(b - a);
    let density_peak = min(base_density * exp(clamp(-min_ab, -80.0, 40.0)), 1e20);
    let line_factor = select(delta > 1e-4,
        (1.0 - exp(-min(delta, 80.0))) / select(delta > 1e-4, delta, 1.0),
        1.0 - 0.5 * delta + (1.0 / 6.0) * delta * delta);
    let optical_depth = clamp(density_peak * span * line_factor, 0.0, 80.0);
    let transmittance = exp(-optical_depth);
    let sun_amount = pow(saturate(dot(ray_dir, toward_sun)), max(sun_exponent, 1.0));
    let tint = fog_color + sun_inscatter_color * sun_amount;
    return float4(tint * (1.0 - transmittance), transmittance);
}
float3 sgl_fog_composite(float3 scene_color, float4 fog) {
    return scene_color * fog.a + fog.rgb;
}
float3 sgl_fog_composite_premultiplied(float3 premul_color, float3 coverage_alpha, float4 fog) {
    return premul_color * fog.a + fog.rgb * coverage_alpha;
}
