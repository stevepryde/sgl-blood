// SPDX-License-Identifier: MIT OR Apache-2.0
// Shift in local metres before the instance transform. Keep the rest of
// the shading neutral, with a constant open-water coast.
float3 displace(Vertex v) { return v.p - float3(16., 0., 0.); }
MaterialSurface finish_surface(MaterialSurface s, SurfaceContext ctx) { return s; }
float3 transmission() { return float3(0.); }
float ambient_scale(float3 p) { return 1.; }
float3 finish_light(float3 input, MaterialSurface s, float3 p, float3 view, float rough) { return input; }
bool mirrored_surface() { return false; }
float3 sky_layer(float3 base, float3 ray) { return base; }
float3 atmosphere(EffectContext ctx) { return float3(0.); }
float3 extra_irradiance(float3 p) { return float3(0.); }
float pulse(Emitter e) { return 1.; }
float coast_distance(float2 x) { return 16. * coast.SampleLevel(linear_sampler, x / 96., 0.).x; }
float swell_at(float2 x) { return .2; }
float3 local_wave(float2 x, float t) { return float3(0.); }
float churn_at(float2 x) { return 16.; }
float whitewash(float2 x, float t, float swell, float dist) { return 0.; }
float4 sprite_color(Particle v) { return v.color; }
