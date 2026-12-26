// SPDX-License-Identifier: MIT OR Apache-2.0
// Scene constants come from shader.blood. Emit references to those globals
// without allocating a GPU binding or baking a scene into the offline build.
#define STRINGIFY(x) #x
#define SCENE(type, name) \
    __target_intrinsic(metal, STRINGIFY((name))) \
    __target_intrinsic(wgsl, STRINGIFY((name))) type get_##name();
SCENE(uint, GRID_WIDTH)
SCENE(uint, SHADOW_SIZE)
SCENE(uint, MAX_LIGHTS)
SCENE(uint, MAX_EMITTERS)
SCENE(uint, LIGHT_COUNT)
SCENE(uint, EMITTER_COUNT)
SCENE(bool, HAS_WATER)
SCENE(bool, HAS_SPOT)
SCENE(bool, OUTPUT_SRGB)
SCENE(float2, water_origin)
SCENE(float3, sun)
SCENE(float3, solar)
SCENE(float3, sx)
SCENE(float3, sy)
SCENE(float3, spot)
SCENE(float3, axis)
SCENE(float3, side)
SCENE(float3, vertical)
SCENE(float3, spot_color)
SCENE(float, spot_power)
SCENE(float, spot_range)

typedef float4 Sprite[3];

struct Frame
{
    float4 eye;
    float4 right;
    float4 up;
    float4 fwd;
    float4 viewport;
    // Pass number, reflection height, second mirror. The scene clock is in eye.w.
    float4 mode;
    float4 shadow[4];
    float4 probe;
};

struct Lamp
{
    float4 pos;
    float4 energy;
    float4 shape;
};

struct Emitter
{
    float4 pos;
    float4 color;
};

[[vk::binding(0, 0)]] ConstantBuffer<Frame> cam;
[[vk::binding(1, 0)]] SamplerState linear_sampler;
[[vk::binding(2, 0)]] DepthTexture2DArray shadow_map;
[[vk::binding(3, 0)]] SamplerComparisonState cmp;
[[vk::binding(4, 0)]] StructuredBuffer<Lamp> lamps;
[[vk::binding(5, 0)]] Texture2D<float4> probes;
[[vk::binding(6, 0)]] Texture2D<float4> planar;
[[vk::binding(7, 0)]] Texture2D<float4> secondary;
[[vk::binding(8, 0)]] Texture2D<float4> scene;
[[vk::binding(9, 0)]] Texture2D<float4> coast;
[[vk::binding(10, 0)]] Texture2DArray<float4> flux;
[[vk::binding(11, 0)]] StructuredBuffer<Emitter> emitters;
[[vk::binding(12, 0)]] StructuredBuffer<Sprite> sprites;
[[vk::binding(13, 0)]] Texture2D<float4> mist;

static const float PI = 3.14159265;
// Four fixed cascades. The first covering cascade contributes 32 taps at most.
static const uint CASCADES = 4u;
static const int RSM_TAPS = 32;

struct Screen
{
    float4 pos : SV_Position;
    float2 uv : TEXCOORD0;
};

[shader("vertex")]
Screen screen(uint i : SV_VertexID)
{
    let uv = float2(float((i << 1u) & 2u), float(i & 2u));
    return Screen(float4(uv * float2(2, -2) + float2(-1, 1), 1., 1.), uv);
}

float4 project(float3 p)
{
    let v = p - cam.eye.xyz;
    let z = dot(v, cam.fwd.xyz);
    return float4(dot(v, cam.right.xyz) * cam.right.w, dot(v, cam.up.xyz) * cam.up.w, z - cam.fwd.w, z);
}

float3 direction(float2 uv)
{
    let q = (uv * 2. - 1.) / float2(cam.right.w, -cam.up.w);
    return cam.fwd.xyz + q.x * cam.right.xyz + q.y * cam.up.xyz;
}

float4 shadow_pos(float3 p, uint i)
{
    if (i == 4u)
    {
        let v = p - get_spot();
        let z = dot(v, get_axis());
        return float4(dot(v, get_side()) / .33, dot(v, get_vertical()) / .33, z - .1, z);
    }
    let h = cam.shadow[i];
    let v = p - h.xyz;
    return float4(dot(v, get_sx()) / h.w, dot(v, get_sy()) / h.w, .5 - dot(v, get_sun()) / 360., 1.);
}

float pcf(float4 c, uint i, float r)
{
    let uv = c.xy / c.w * float2(.5, -.5) + .5;
    let depth = c.z / c.w;
    let a = float2(.37, .93) * r / float(get_SHADOW_SIZE());
    let b = float2(a.y, -a.x);
    return .25 * (shadow_map.SampleCmpLevelZero(cmp, float3(uv + a, i), depth) +
                  shadow_map.SampleCmpLevelZero(cmp, float3(uv - a, i), depth) +
                  shadow_map.SampleCmpLevelZero(cmp, float3(uv + b, i), depth) +
                  shadow_map.SampleCmpLevelZero(cmp, float3(uv - b, i), depth));
}

float visibility(float3 p, float3 n, float d)
{
    if (d > 146.)
    {
        return 1.;
    }
    for (var i = 0u; i < CASCADES; i++)
    {
        let h = cam.shadow[i].w;
        let c = shadow_pos(p + (n * 1.3 + get_sun() * .6) * h / (.5 * float(get_SHADOW_SIZE())), i);
        let edge = max(abs(c.x), abs(c.y));
        if (edge < .997)
        {
            let a = pcf(c, i, 1.22);
            if (edge < .87)
            {
                return a;
            }
            var b = 1.;
            if (i < 3u)
            {
                b = pcf(shadow_pos(p + (n * 1.3 + get_sun() * .6) * cam.shadow[i + 1u].w /
                                           (.5 * float(get_SHADOW_SIZE())),
                                   i + 1u),
                        i + 1u, 1.);
            }
            return lerp(a, b, smoothstep(.87, .997, edge));
        }
    }
    return 1.;
}

float3 fog(float3 rgb, float d, float3 ray)
{
    let forward_scatter = pow(max(0., dot(ray, get_sun())), 5.);
    let haze = float3(.43, .57, .70) + float3(1., .71, .38) * forward_scatter * 1.2;
    let air = exp(-.00165 * d * exp(-.064 * max(-1., cam.eye.y + ray.y * d * .4 - 1.)));
    let far = .51 * (1. - exp(-.0032 * max(0., d - 29.)));
    return lerp(lerp(rgb, haze, 1. - air), float3(.28, .433, .59), far);
}

float3 sky_color(float3 ray)
{
    let mu = max(0., dot(ray, get_sun()));
    let air = 1. / max(.07, ray.y + .075);
    let tr = exp(-float3(.095, .175, .32) * air);
    let rayleigh = (1. - tr) * float3(.69, .95, 1.4) * (.75 + .35 * mu * mu);
    let mie = .034 * (1. - .82 * .82) / pow(1. + .82 * .82 - 1.64 * mu, 1.5);
    let disc = (cam.mode.x == 7. ? 180. : 3.) * smoothstep(.999975, .999997, mu);
    let color = rayleigh + float3(1., .81, .5) * (mie * air + disc) * tr;
    return sky_layer(lerp(float3(.88, .96, 1.), color, smoothstep(-.02, .15, ray.y)), ray);
}

[shader("fragment")]
float4 sky(Screen s) : SV_Target0
{
    return float4(sky_color(normalize(direction(s.uv))), 3000.);
}

// Each slice occupies 32 rows. Gather sun-facing surface samples in light
// space, rejecting distant hits using their measured depth.
[shader("fragment")]
float4 irradiance(Screen s) : SV_Target0
{
    let cell = float3(floor(s.pos.x), floor(s.pos.y / 32.), fmod(floor(s.pos.y), 32.));
    let p = cam.probe.xyz + cell * cam.probe.w;
    var energy = float3(0.);
    for (var i = 0u; i < CASCADES; i++)
    {
        let c = shadow_pos(p, i);
        if (max(abs(c.x), abs(c.y)) > .91)
        {
            continue;
        }
        for (var j = 0; j < RSM_TAPS; j++)
        {
            let a = float(j) * 2.39996;
            let r = .35 + .135 * float(j);
            let xy = c.xy + float2(cos(a), sin(a)) * r / cam.shadow[i].w;
            let q = int2((xy * float2(.5, -.5) + .5) * float(get_SHADOW_SIZE()));
            if (all(q >= int2(0)) && all(q < int2(int(get_SHADOW_SIZE()))))
            {
                let dz = (shadow_map.Load(int4(q, i, 0)) - c.z) * 360.;
                energy += flux.Load(int4(q, i, 0)).rgb * (1. / (1. + .27 * dz * dz + .12 * r * r));
            }
        }
        break;
    }
    energy *= get_solar() * .025;
    for (var j = 0u; j < min(get_MAX_EMITTERS(), get_EMITTER_COUNT()); j++)
    {
        let e = emitters[j];
        let v = p - e.pos.xyz;
        let d2 = dot(v, v);
        if (d2 < 9.)
        {
            energy += e.color.rgb * e.pos.w * pulse(e) * max(0., 1. - d2 / 9.) / (.32 + d2);
        }
    }
    return float4(energy + extra_irradiance(p), 1.);
}

float3 indirect(float3 p)
{
    let v = (p - cam.probe.xyz) / cam.probe.w;
    let q = clamp(v, float3(0.), float3(31., 10.99, 31.));
    let uv = (q.xz + .5 + float2(0., floor(q.y) * 32.)) / float2(32, 384);
    let a = probes.SampleLevel(linear_sampler, uv, 0.).rgb;
    let b = probes.SampleLevel(linear_sampler, uv + float2(0., 1. / 12.), 0.).rgb;
    return lerp(a, b, frac(q.y)) * (1. - smoothstep(0., 3., length(q - v)));
}

#include "weather.slang"
#include "forward.slang"
#include "water.slang"
#include "ao.slang"
#include "post.slang"
#include "style.slang"
