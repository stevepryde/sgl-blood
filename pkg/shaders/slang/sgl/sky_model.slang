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
// Apache-2.0, ../../LICENSE-bevy.txt). Bevy's names and order. Departures:
// the planet's radii are shading/sky.wgsl's constants, not an `Atmosphere`
// uniform's fields, so no function takes one; and
// sample_transmittance_lut_segment, which only aerial perspective reads, is
// not ported. Part of the sky module (shading/sky.wgsl).

// Bruneton's paper calls the surface and exosphere "bottom radius" and "top
// radius": SKY_GROUND_RADIUS and SKY_TOP_RADIUS.

// Mapping from view height (r) and zenith cos angle (mu) to UV coordinates in
// the transmittance LUT, assuming r between ground and top atmosphere boundary,
// and mu = cos(zenith_angle). Chosen to increase precision near the ground and
// to work around a discontinuity at the horizon. See Bruneton and Neyret 2008,
// "Precomputed Atmospheric Scattering" section 4.
float2 transmittance_lut_r_mu_to_uv(float r,float mu) {
 // Distance along a horizontal ray from the ground to the top atmosphere boundary.
 let H=sqrt(SKY_TOP_RADIUS*SKY_TOP_RADIUS-SKY_GROUND_RADIUS*SKY_GROUND_RADIUS);
 // Distance from a point at height r to the horizon; ignores r below the ground.
 let rho=sqrt(max(r*r-SKY_GROUND_RADIUS*SKY_GROUND_RADIUS,0.));
 // Distance from a point at height r to the top atmosphere boundary at zenith angle mu.
 let d=distance_to_top_atmosphere_boundary(r,mu);
 // Minimum and maximum distance to the top atmosphere boundary from a point at
 // height r: straight up, and grazing the horizon.
 let d_min=SKY_TOP_RADIUS-r;
 let d_max=rho+H;
 let u=(d-d_min)/(d_max-d_min);
 let v=rho/H;
 return float2(u,v);
}

// Inverse of the mapping above, from UV coordinates in the transmittance LUT to
// view height (r) and zenith cos angle (mu).
float2 transmittance_lut_uv_to_r_mu(float2 uv) {
 // Distance to top atmosphere boundary for a horizontal ray at ground level.
 let H=sqrt(SKY_TOP_RADIUS*SKY_TOP_RADIUS-SKY_GROUND_RADIUS*SKY_GROUND_RADIUS);
 // Distance to the horizon, from which we can compute r.
 let rho=H*uv.y;
 let r=sqrt(rho*rho+SKY_GROUND_RADIUS*SKY_GROUND_RADIUS);
 // Distance to the top atmosphere boundary for the ray (r,mu), and its minimum
 // and maximum values over all mu, obtained for (r,1) and (r,mu_horizon), from
 // which we can recover mu.
 let d_min=SKY_TOP_RADIUS-r;
 let d_max=rho+H;
 let d=d_min+uv.x*(d_max-d_min);
 float mu = {};
 if (d==0.) {
  mu=1.;
 } else {
  mu=(H*H-rho*rho-d*d)/(2.*r*d);
 }
 mu=clamp(mu,-1.,1.);
 return float2(r,mu);
}

// Simplified ray-sphere intersection, with the ray from radius r <= the top
// radius at zenith cosine mu and the sphere of the top radius centred on the
// planet: the quadratic of line-sphere intersection under those assumptions.
float distance_to_top_atmosphere_boundary(float r,float mu) {
 // Ignores r above the top radius.
 let positive_discriminant=max(r*r*(mu*mu-1.)+SKY_TOP_RADIUS*SKY_TOP_RADIUS,0.);
 return max(-r*mu+sqrt(positive_discriminant),0.);
}

// Simplified ray-sphere intersection as above, with the ground.
float distance_to_bottom_atmosphere_boundary(float r,float mu) {
 let positive_discriminant=max(r*r*(mu*mu-1.)+SKY_GROUND_RADIUS*SKY_GROUND_RADIUS,0.);
 return max(-r*mu-sqrt(positive_discriminant),0.);
}
bool ray_intersects_ground(float r,float mu) {
 return mu<0.&&r*r*(mu*mu-1.)+SKY_GROUND_RADIUS*SKY_GROUND_RADIUS>=0.;
}

// The procedural sky's model (FrameEnvironment::Sky): Hillaire 2020, "A
// Scalable and Production Ready Sky and Atmosphere Rendering Technique"
// (EGSR), as Bevy 9d120361303727a66b62f31f0d053793af62417a ports it in
// crates/bevy_pbr/src/atmosphere/functions.wesl and transmittance_lut.wesl
// (MIT OR Apache-2.0, ../../LICENSE-bevy.txt), with fast_acos, fast_acos_4,
// fast_atan2 and ray_sphere_intersect from crates/bevy_render/src/maths.wesl,
// and Bruneton's transmittance mapping (sky_bruneton.wgsl). Bevy's function
// names and order. One owner each (AR-2): the medium, the tables' sizes and
// mappings, and the transmittance integral, whose Rust twin is
// shading/sky.rs. The stage that computes the tables is stages/sky; the
// opaque stage's backdrop draw reads the sky-view table. Metres; the up axis
// is +Y and the planet's centre lies straight below the camera.
//
// Departures from Bevy, each for the reason given:
// 1. The medium is analytic, and its numbers are constants here, not an
//    asset's: Hillaire's Earth as Wicked Engine
//    4323a33c94d021d45404adaf863e9b01673ab365 holds it
//    (WickedEngine/shaders/ShaderInterop_Weather.h 62-94, MIT,
//    ../../LICENSE-wicked.txt), in metres, which Bevy samples from two medium
//    textures built from its `ScatteringMedium`. Bevy 9d12036's
//    `ScatteringMedium::earth` is not followed: it swaps the Mie pair and
//    its falloffs of 8/60 and 1.2/60 of a 100 km shell are 13.3 km and 2 km.
//    `SkyAtmosphere` holds the game's scales of the three densities
//    (Sky::rayleigh, mie, ozone) and the ground's albedo; the planet's radii
//    are constants, so `Atmosphere` and its transform go.
// 2. The transmittance integral (ray_optical_depth) samples uniform steps at
//    their midpoints. Bevy weights sample i by t_i - t_(i-1) with samples
//    at 0.3 of each step, a right-endpoint sum, which at 40 samples
//    overstates Earth's transmittance by 4 % in blue at the zenith and 21 %
//    at 10° elevation; the midpoint form is within 0.2 % and 0.8 % (both
//    against a 400,000-step integral). The other marches keep Bevy's form.
// 3. Sample counts are compile-time caps (AR-12), not uniform fields:
//    SKY_TRANSMITTANCE_SAMPLES and the stage's.
// 4. A table sampler is passed to each table read with its table, as
//    callers bind them in different groups.
// 5. Each sample of a march evaluates the media's densities once
//    (sample_medium), and the phase-weighted scattering takes them
//    (sample_scattering): Bevy's sample_density_lut, read once for
//    absorption and once for scattering, and its sample_scattering_lut, read
//    again for each light, become one evaluation of the same values.

// Bevy's maths constants, named apart from the programs this module joins.
// π
static const float SKY_PI=3.141592653589793;
// 2π
static const float SKY_PI_2=6.283185307179586;
// π/2
static const float SKY_HALF_PI=1.57079632679;
// 1 / (2π)
static const float SKY_FRAC_2_PI=0.15915494309;
// 3 / (16π)
static const float SKY_FRAC_3_16_PI=0.0596831036594607509;
// 1 / (4π)
static const float SKY_FRAC_4_PI=0.07957747154594767;
static const float3 SKY_MIN_EXTINCTION=float3(1e-12);
// Where in each segment the stage's marches sample it (0 its start, 0.5 its
// middle, 1 its end): Bevy's MIDPOINT_RATIO, nearer the start for the
// density's exponential falloff. The transmittance integral samples
// midpoints (departure 2).
static const float SKY_MIDPOINT_RATIO=0.3;

// The planet (Wicked Engine's Earth, in metres): the radius of its surface and
// of the top of its atmosphere. Rust twins: shading::sky.
static const float SKY_GROUND_RADIUS=6360000.;
static const float SKY_TOP_RADIUS=6460000.;
// Rayleigh scattering per metre at the ground, which does not absorb; its
// density falls off as exp(-h / SKY_RAYLEIGH_SCALE_HEIGHT).
static const float3 SKY_RAYLEIGH_SCATTERING=float3(5.802e-6,13.558e-6,33.1e-6);
static const float SKY_RAYLEIGH_SCALE_HEIGHT=8000.;
// Mie scattering and extinction per metre at the ground, grey; its density
// falls off as exp(-h / SKY_MIE_SCALE_HEIGHT); its phase is Henyey-Greenstein
// of asymmetry SKY_MIE_ASYMMETRY (Bevy's PhaseFunction::Mie).
static const float SKY_MIE_SCATTERING=3.996e-6;
static const float SKY_MIE_EXTINCTION=4.440e-6;
static const float SKY_MIE_SCALE_HEIGHT=1200.;
static const float SKY_MIE_ASYMMETRY=0.8;
// Ozone absorption per metre where it is densest, which does not scatter; its
// density is a tent, 1 at SKY_OZONE_PEAK and 0 SKY_OZONE_HALF_WIDTH below and
// above it (10 and 40 km).
static const float3 SKY_OZONE_ABSORPTION=float3(0.650e-6,1.881e-6,0.085e-6);
static const float SKY_OZONE_PEAK=25000.;
static const float SKY_OZONE_HALF_WIDTH=15000.;

// The tables (Bevy's AtmosphereSettings defaults), RGBA16F. Rust twins:
// stages::sky.
static const uint SKY_TRANSMITTANCE_WIDTH=256u;
static const uint SKY_TRANSMITTANCE_HEIGHT=128u;
static const uint SKY_MULTISCATTERING_SIZE=32u;
static const uint SKY_VIEW_WIDTH=400u;
static const uint SKY_VIEW_HEIGHT=200u;
// The transmittance integral's steps (Bevy's transmittance_lut_samples): the
// loop's cap (AR-12). Rust twin: shading::sky.
static const uint SKY_TRANSMITTANCE_SAMPLES=40u;

// The aerial volume over the camera's frustum (stages/sky/aerial_view_lut.wgsl):
// its columns across and down (Bevy's aerial_view_lut_size.xy), its depth
// slices (Bevy's aerial_view_lut_size.z) and how far along the view ray the
// last ends, metres (Bevy's aerial_view_lut_max_distance). Rust twins:
// shading::sky.
static const uint AERIAL_SIDE=32u;
static const uint AERIAL_SLICES=32u;
static const float AERIAL_REACH=32000.;

// The game's sky as the stage takes it (Sky::resolved): the planet ground's
// linear albedo and the three media's densities as scales of Earth's.
struct SkyAtmosphere {
 float4 ground_rayleigh;
 float mie;
 float ozone;
};

// MATHS (Bevy's maths.wesl)

// Returns the distances along the ray to its intersections with a sphere
// centred at the origin: r is the distance from the sphere's centre to the
// ray's origin, mu the cosine of the ray's zenith angle. vec2(-1) for none.
float2 ray_sphere_intersect(float r,float mu,float sphere_radius) {
 let discriminant=r*r*(mu*mu-1.)+sphere_radius*sphere_radius;
 // No intersection
 if (discriminant<0.) {
  return float2(-1.);
 }
 let q=-r*mu;
 let sqrt_discriminant=sqrt(discriminant);
 // Return both intersection distances
 return float2(q-sqrt_discriminant,q+sqrt_discriminant);
}

// Slightly less accurate than fast_acos_4, but much simpler.
float fast_acos(float in_x) {
 let x=abs(in_x);
 var res=-0.156583*x+SKY_HALF_PI;
 res*=sqrt(1.-x);
 return select(in_x>=0., res, SKY_PI-res);
}

// 4th order polynomial approximation, 7e-5 radians precision (Handbook of
// Mathematical Functions, M. Abramowitz and I.A. Stegun).
float fast_acos_4(float x) {
 let x1=abs(x);
 let x2=x1*x1;
 let x3=x2*x1;
 float s = {};
 s=-0.2121144*x1+1.5707288;
 s=0.0742610*x2+s;
 s=-0.0187293*x3+s;
 s=sqrt(1.-x1)*s;
 // acos function mirroring
 return select(x>=0., s, SKY_PI-s);
}
float fast_atan2(float y,float x) {
 var t0=max(abs(x),abs(y));
 var t1=min(abs(x),abs(y));
 var t3=t1/t0;
 var t4=t3*t3;
 t0=0.0872929;
 t0=t0*t4-0.301895;
 t0=t0*t4+1.;
 t3=t0*t3;
 t3=select(abs(y)>abs(x), (0.5*SKY_PI)-t3, t3);
 t3=select(x<0., SKY_PI-t3, t3);
 t3=select(y>0., t3, -t3);
 return t3;
}

// LUT UV PARAMETERIZATIONS
float2 unit_to_sub_uvs(float2 val,float2 resolution) {
 return (val+0.5/resolution)*(resolution/(resolution+1.));
}
float2 sub_uvs_to_unit(float2 val,float2 resolution) {
 return (val-0.5/resolution)*(resolution/(resolution-1.));
}
float2 multiscattering_lut_r_mu_to_uv(float r,float mu) {
 let u=0.5+0.5*mu;
 let v=saturate((r-SKY_GROUND_RADIUS)/(SKY_TOP_RADIUS-SKY_GROUND_RADIUS));
 return unit_to_sub_uvs(float2(u,v),float2(float(SKY_MULTISCATTERING_SIZE)));
}
float2 multiscattering_lut_uv_to_r_mu(float2 uv) {
 let adj_uv=sub_uvs_to_unit(uv,float2(float(SKY_MULTISCATTERING_SIZE)));
 let r=lerp(SKY_GROUND_RADIUS,SKY_TOP_RADIUS,adj_uv.y);
 let mu=adj_uv.x*2.-1.;
 return float2(r,mu);
}
float2 sky_view_lut_r_mu_azimuth_to_uv(float r,float mu,float azimuth) {
 let u=(azimuth*SKY_FRAC_2_PI)+0.5;
 let v_horizon=sqrt(r*r-SKY_GROUND_RADIUS*SKY_GROUND_RADIUS);
 let cos_beta=v_horizon/r;
 // fast_acos_4 for better precision at small angles, against artifacts at
 // the horizon.
 let beta=fast_acos_4(cos_beta);
 let horizon_zenith=SKY_PI-beta;
 let view_zenith=fast_acos_4(mu);
 // A non-linear transformation compresses more texels near the horizon,
 // where high-frequency details matter most: l is latitude in [-π/2, π/2]
 // and v is texture coordinate in [0,1].
 let l=view_zenith-horizon_zenith;
 let abs_l=abs(l);
 let v=0.5+0.5*sign(l)*sqrt(abs_l/SKY_HALF_PI);
 return unit_to_sub_uvs(float2(u,v),float2(float(SKY_VIEW_WIDTH),float(SKY_VIEW_HEIGHT)));
}
float2 sky_view_lut_uv_to_zenith_azimuth(float r,float2 uv) {
 let adj_uv=sub_uvs_to_unit(float2(uv.x,1.-uv.y),float2(float(SKY_VIEW_WIDTH),float(SKY_VIEW_HEIGHT)));
 let azimuth=(adj_uv.x-0.5)*SKY_PI_2;
 // Horizon parameters
 let v_horizon=sqrt(r*r-SKY_GROUND_RADIUS*SKY_GROUND_RADIUS);
 let cos_beta=v_horizon/r;
 let beta=fast_acos_4(cos_beta);
 let horizon_zenith=SKY_PI-beta;
 // Inverse of the horizon-detail mapping, recovering the latitude from the
 // texture coordinate.
 let t=abs(2.*(adj_uv.y-0.5));
 let l=sign(adj_uv.y-0.5)*SKY_HALF_PI*t*t;
 return float2(horizon_zenith-l,azimuth);
}

// LUT SAMPLING
float3 sample_transmittance_lut(Texture2D<float4> lut,SamplerState lut_sampler,float r,float mu) {
 let uv=transmittance_lut_r_mu_to_uv(r,mu);
 return lut.SampleLevel(lut_sampler, uv, 0.).rgb;
}
float3 sample_multiscattering_lut(Texture2D<float4> lut,SamplerState lut_sampler,float r,float mu) {
 let uv=multiscattering_lut_r_mu_to_uv(r,mu);
 return lut.SampleLevel(lut_sampler, uv, 0.).rgb;
}

// The sky-view table's in-scattered radiance toward ray_dir (world axes) from
// radius r: its azimuth is about +Y from -Z toward +X, as Bevy's atmosphere
// space measures it, in world axes.
float3 sample_sky_view_lut(Texture2D<float4> lut,SamplerState lut_sampler,float r,float3 ray_dir) {
 let mu=ray_dir.y;
 let azimuth=fast_atan2(ray_dir.x,-ray_dir.z);
 let uv=sky_view_lut_r_mu_azimuth_to_uv(r,mu,azimuth);
 return lut.SampleLevel(lut_sampler, uv, 0.).rgb;
}

// ATMOSPHERE SAMPLING (analytic, departures 1 and 5)

// The three media's densities at radius r, each relative to its own peak and
// scaled by the game's: Rayleigh's, Mie's and ozone's. Heights outside the
// atmosphere take its nearest boundary's, as Bevy's density texture clamps.
float3 sky_densities(float3 scales,float r) {
 let h=clamp(r-SKY_GROUND_RADIUS,0.,SKY_TOP_RADIUS-SKY_GROUND_RADIUS);
 let rayleigh=exp(-h/SKY_RAYLEIGH_SCALE_HEIGHT);
 let mie=exp(-h/SKY_MIE_SCALE_HEIGHT);
 let ozone=max(1.-abs(h-SKY_OZONE_PEAK)/SKY_OZONE_HALF_WIDTH,0.);
 return float3(rayleigh*scales.x,mie*scales.y,ozone*scales.z);
}

// The medium at one point: its densities (sky_densities), and its scattering
// and extinction (absorption plus scattering) per metre.
struct SkyMedium {
 float3 densities;
 float3 scattering;
 float3 extinction;
};

// The medium at radius r, from one evaluation of its densities: Bevy's
// sample_density_lut's two components (absorption and scattering) at once.
// Rust twin: shading::sky::extinction.
SkyMedium sample_medium(float3 scales,float r) {
 let density=sky_densities(scales,r);
 let absorption=float3((SKY_MIE_EXTINCTION-SKY_MIE_SCATTERING)*density.y)+SKY_OZONE_ABSORPTION*density.z;
 let scattering=SKY_RAYLEIGH_SCATTERING*density.x+float3(SKY_MIE_SCATTERING*density.y);
 return SkyMedium(density,scattering,absorption+scattering);
}

// The medium's scattering per metre at densities `density` (sample_medium's)
// times each medium's phase function, for a light whose direction's dot
// product with the view ray (which points away from the viewer) is
// neg_LdotV: Bevy's sample_scattering_lut, with its PhaseFunction::sample's
// Rayleigh and Mie (Henyey-Greenstein).
float3 sample_scattering(float3 density,float neg_LdotV) {
 let rayleigh_phase=SKY_FRAC_3_16_PI*(1.+neg_LdotV*neg_LdotV);
 let g=SKY_MIE_ASYMMETRY;
 let denom=1.+g*g-2.*g*neg_LdotV;
 let mie_phase=SKY_FRAC_4_PI*(1.-g*g)/(denom*sqrt(denom));
 return SKY_RAYLEIGH_SCATTERING*density.x*rayleigh_phase+float3(SKY_MIE_SCATTERING*density.y*mie_phase);
}

// TRANSFORM UTILITIES
float max_atmosphere_distance(float r,float mu) {
 let t_top=distance_to_top_atmosphere_boundary(r,mu);
 let t_bottom=distance_to_bottom_atmosphere_boundary(r,mu);
 let hits=ray_intersects_ground(r,mu);
 return lerp(t_top,t_bottom,float(hits));
}

// The up vector at distance t along ray_dir from a point at radius r straight
// above the planet's centre (+Y: the world is locally flat).
float3 get_local_up(float r,float t,float3 ray_dir) {
 return normalize(float3(0.,r,0.)+t*ray_dir);
}

// Given a ray starting at radius r with mu = cos(zenith angle), and a distance
// t along it, the radius at t.
float get_local_r(float r,float mu,float t) {
 return sqrt(t*t+2.*r*mu*t+r*r);
}
float3 zenith_azimuth_to_ray_dir(float zenith,float azimuth) {
 let sin_zenith=sin(zenith);
 let mu=cos(zenith);
 let sin_azimuth=sin(azimuth);
 let cos_azimuth=cos(azimuth);
 return float3(sin_azimuth*sin_zenith,mu,-cos_azimuth*sin_zenith);
}
struct RaymarchSegment {
 float start;
 float end;
};
RaymarchSegment get_raymarch_segment(float r,float mu) {
 // Both intersection points with the atmosphere and the ground.
 let atmosphere_intersections=ray_sphere_intersect(r,mu,SKY_TOP_RADIUS);
 let ground_intersections=ray_sphere_intersect(r,mu,SKY_GROUND_RADIUS);
 RaymarchSegment segment = {};
 if (r<SKY_GROUND_RADIUS) {
  // Inside the planet: from the bottom of the atmosphere.
  segment.start=ground_intersections.y;
  segment.end=atmosphere_intersections.y;
 } else if (r<SKY_TOP_RADIUS) {
  // Inside the atmosphere.
  segment.start=0.;
  segment.end=select(ray_intersects_ground(r,mu), ground_intersections.x, atmosphere_intersections.y);
 } else {
  // Outside the atmosphere.
  if (atmosphere_intersections.x<0.) {
   // No intersection with the atmosphere.
   return segment;
  }
  // From the atmosphere's entry to its exit or the ground.
  segment.start=atmosphere_intersections.x;
  segment.end=select(ray_intersects_ground(r,mu), ground_intersections.x, atmosphere_intersections.y);
 }
 return segment;
}

// THE TRANSMITTANCE INTEGRAL (transmittance_lut.wesl, departure 2)

// The optical depth of the medium from radius r along zenith cosine mu to the
// top atmosphere boundary (or the ground): SKY_TRANSMITTANCE_SAMPLES uniform
// steps, each sampled at its midpoint. Rust twin: shading::sky::optical_depth.
float3 ray_optical_depth(float3 scales,float r,float mu) {
 let t_max=max_atmosphere_distance(r,mu);
 let dt=t_max/float(SKY_TRANSMITTANCE_SAMPLES);
 var optical_depth=float3(0.);
 for (var i=0u;i<SKY_TRANSMITTANCE_SAMPLES;i++) {
  let t_i=dt*(float(i)+0.5);
  let r_i=get_local_r(r,mu,t_i);
  optical_depth+=sample_medium(scales,r_i).extinction*dt;
 }
 return optical_depth;
}

// THE AERIAL VOLUME'S MAPPING (the writer, stages/sky/aerial_view_lut.wgsl,
// and the reader, the fog's integration, both take it)

// How far along the view ray slice `slice` of the aerial volume ends, metres:
// AERIAL_REACH × ((slice + 1) / AERIAL_SLICES)², slices spaced by the square
// as Wicked Engine 4323a33 spaces its camera volume
// (WickedEngine/shaders/skyAtmosphere.hlsli GetAerialPerspectiveTransmittance,
// w = sqrt(slice / AP_SLICE_COUNT), MIT, ../../LICENSE-wicked.txt). Slice 0
// ends 31.25 m out; Bevy's linear slices end every kilometre.
float aerial_slice_distance(float slice) {
 let end=(slice+1.)/float(AERIAL_SLICES);
 return AERIAL_REACH*end*end;
}

float aerial_coordinate(float distance) {
 return sqrt(max(distance,0.)/AERIAL_REACH)-.5/float(AERIAL_SLICES);
}
// What lies between the camera and `distance` metres along the ray through
// `uv` on the frame: the in-scattered radiance (rgb) and mean transmittance
// (a) the aerial volume `volume` holds, faded linearly to nothing over the
// first slice, as Bevy and Wicked Engine fade theirs (their first slice holds
// its whole length).
float4 sample_aerial_volume(Texture3D<float4> volume,SamplerState volume_sampler,float2 uv,float distance) {
 let air=volume.SampleLevel(volume_sampler, float3(uv,aerial_coordinate(distance)), 0.);
 let fade=saturate(distance/aerial_slice_distance(0.));
 return float4(air.rgb*fade,lerp(1.,air.a,fade));
}

static const uint SKY_DIRECTIONAL_LIGHTS = 2u;
float2 sgl_froxel_ndc(float2 unit) { return float2(unit.x * 2.0 - 1.0, 1.0 - unit.y * 2.0); }
float3 sgl_froxel_view_position(float4 projection, float2 ndc, float depth) {
    return float3((ndc + projection.zw) * depth / projection.xy, -depth);
}
// Each directional light's disc toward ray_dir_ws, through the air, where the
// planet does not hide it: Bevy 9d120361303727a66b62f31f0d053793af62417a
// crates/bevy_pbr/src/atmosphere/functions.wesl's sample_sun_radiance (MIT OR
// Apache-2.0, ../../LICENSE-bevy.txt), its antialiased edge and its ground
// test. The CPU packs each disc's radiance, the light's colour times its
// illuminance times the air's transmittance toward it over the disc's solid
// angle (`view::frame_uniform`), so the backdrop needs no transmittance
// table; an absent or off light's disc is black.
float3 sample_sun_disc_radiance(float3 ray_dir_ws, float r, float4 dirs[2], float4 discs[2]) {
 let mu_view=ray_dir_ws.y;
 let shadow_factor=float(!ray_intersects_ground(r,mu_view));
 var sun_radiance=float3(0.);
 for (var light_i=0u;light_i<SKY_DIRECTIONAL_LIGHTS;light_i++) {
  let disc=discs[light_i];
  // Any nonzero length; an off light's zero direction stays zero.
  let toward=dirs[light_i].xyz;
  let direction_to_light=toward*rsqrt(max(dot(toward,toward),1e-30));
  let neg_LdotV=dot(direction_to_light,ray_dir_ws);
  let angle_to_sun=fast_acos(clamp(neg_LdotV,-1.,1.));
  let w=max(0.5*fwidth(angle_to_sun),1e-6);
  let factor=1.-smoothstep(disc.a-w,disc.a+w,angle_to_sun);
  sun_radiance+=disc.rgb*factor*shadow_factor;
 }
 return sun_radiance;
}
