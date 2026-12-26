// SPDX-License-Identifier: MIT OR Apache-2.0
// Scene::style replaces these functions. No entry points or bindings are
// required from the game. Use only the inputs available in the calling pass.

// Material callbacks. 'mat' is (variant, alpha cutoff, parameter 0, parameter 1).
float3 displace(Vertex v)
{
    return v.p;
}

MaterialSurface finish_surface(MaterialSurface input, SurfaceContext ctx)
{
    var s = input;
    s.base_color *= ctx.instance;
    return s;
}

float3 transmission()
{
    return float3(0.);
}

float ambient_scale(float3 p)
{
    return 1.;
}

float3 finish_light(float3 input, MaterialSurface s, float3 p, float3 view, float rough)
{
    return input;
}

// Variant 1 receives the secondary mirror or the ocean reflection.
bool mirrored_surface()
{
    return mat.x == 1.;
}

// Environment and irradiance callbacks.
float3 sky_layer(float3 base, float3 ray)
{
    return base;
}

float3 atmosphere(EffectContext ctx)
{
    return float3(0.);
}

float3 extra_irradiance(float3 p)
{
    return float3(0.);
}

float pulse(Emitter e)
{
    return 1.;
}

// Ocean callbacks. The default coast field covers the dense square and
// encodes distances from 0 to 16 metres. A white texel means open water.
float coast_distance(float2 x)
{
    return 16. * coast.SampleLevel(linear_sampler, (x - get_water_origin()) / 96., 0.).x;
}

float swell_at(float2 x)
{
    return .2;
}

float3 local_wave(float2 x, float t)
{
    return float3(0.);
}

float churn_at(float2 x)
{
    return 16.;
}

float whitewash(float2 x, float t, float swell, float dist)
{
    return 0.;
}

// A soft billboard with premultiplication left to the blend stage.
float4 sprite_color(Particle v)
{
    return float4(v.color.rgb, v.color.a * saturate(1. - dot(v.uv, v.uv)));
}
