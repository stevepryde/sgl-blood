// SPDX-License-Identifier: MIT OR Apache-2.0
[[vk::binding(0, 1)]] ConstantBuffer<float4> mat;
[[vk::binding(1, 1)]] Texture2D<float4> albedo;
[[vk::binding(2, 1)]] SamplerState repeat_map;
[[vk::binding(3, 1)]] Texture2D<float4> bump;
[[vk::binding(4, 1)]] Texture2D<float4> orm;

struct SurfaceContext
{
    float3 position;
    float3 geometry_normal;
    float3 view;
    float4 color;
    float2 uv;
    float4 instance;
    float time;
    float view_depth;
    float world_pixel_size;
    float3 position_dx;
    float3 position_dy;
};

struct MaterialSurface
{
    float4 base_color;
    float3 normal;
    float3 emission;
    float roughness;
    float occlusion;
    float specular;
    float ior;
    float clearcoat;
    float coat_roughness;
};

[[vk::constant_id(0)]] const bool alpha_blend = false;

struct Vertex
{
    float3 p : TEXCOORD0;
    float3 n : TEXCOORD1;
    float2 uv : TEXCOORD2;
    float4 tangent : TEXCOORD3;
    float4 color : TEXCOORD4;
    float4 x : TEXCOORD5;
    float4 y : TEXCOORD6;
    float4 z : TEXCOORD7;
    float4 w : TEXCOORD8;
    float4 tint : TEXCOORD9;
};

struct Vary
{
    float4 clip : SV_Position;
    float3 p : TEXCOORD0;
    float3 n : TEXCOORD1;
    float2 uv : TEXCOORD2;
    float4 tangent : TEXCOORD3;
    float4 color : TEXCOORD4;
    float4 tint : TEXCOORD5;
};

[shader("vertex")]
Vary vs(Vertex v)
{
    // Instance columns become rows here. Multiply vectors from the left.
    let rot = float3x3(v.x.xyz, v.y.xyz, v.z.xyz);
    var p = displace(v);
    p = mul(p, rot) + v.w.xyz;
    let scale2 = float3(dot(v.x, v.x), dot(v.y, v.y), dot(v.z, v.z));
    // A reflection reverses the cross product used to recover the bitangent.
    let handedness = (determinant(rot) < 0. ? -v.tangent.w : v.tangent.w);
    return Vary(project(p), p, normalize(mul(v.n / scale2, rot)), v.uv,
                float4(mul(v.tangent.xyz, rot), handedness), v.color, v.tint);
}

struct Caster
{
    float4 clip : SV_Position;
    float2 uv : TEXCOORD0;
    float3 color : TEXCOORD1;
};

[shader("vertex")]
Caster caster(Vertex v)
{
    let p = mul(float4(v.p, 1.), float4x4(v.x, v.y, v.z, v.w));
    return Caster(shadow_pos(p.xyz, uint(cam.mode.x)), v.uv, v.color.rgb * v.tint.rgb);
}

[shader("fragment")]
float4 shadow(Caster v) : SV_Target0
{
    let c = albedo.Sample(repeat_map, v.uv);
    if (c.a < mat.y)
    {
        discard;
    }
    return float4(c.rgb * v.color, 1.);
}

MaterialSurface surface(Vary v, float3 view, float d)
{
    let c = albedo.Sample(repeat_map, v.uv);
    let orm_sample = orm.Sample(repeat_map, v.uv);
    let m = bump.Sample(repeat_map, v.uv).xyz * 2. - 1.;
    let x = ddx(v.p);
    let y = ddy(v.p);
    if (c.a < mat.y)
    {
        discard;
    }
    let n = normalize(v.n) * (dot(view, v.n) >= 0. ? 1. : -1.);
    let tangent = v.tangent.xyz - n * dot(n, v.tangent.xyz);
    let b = tangent * rsqrt(max(1e-8, dot(tangent, tangent)));
    let mapped = normalize(n * max(.08, m.z) + b * m.x + cross(n, b) * v.tangent.w * m.y);
    let ctx =
        SurfaceContext(v.p, n, view, v.color, v.uv, v.tint, cam.eye.w, d, max(length(x), length(y)), x, y);
    var s = MaterialSurface(c * v.color, mapped, float3(0.), orm_sample.g, orm_sample.r, .48, 1.51, 0., .24);
    return finish_surface(s, ctx);
}

float specular(float3 n, float3 v, float3 l, float r, float f)
{
    let hv = l + v;
    let h = hv * rsqrt(max(1e-8, dot(hv, hv)));
    let nh = saturate(dot(n, h));
    let nl = saturate(dot(n, l));
    let nv = max(.03, dot(n, v));
    let a = max(.007, r * r);
    let a2 = a * a;
    let den = nh * nh * (a2 - 1.) + 1.;
    let fresnel = f + (1. - f) * pow(1. - saturate(dot(v, h)), 5.);
    let g = 2. * (nl * lerp(nv, 1., a) + nv * lerp(nl, 1., a));
    return min(6., nl * a2 * fresnel / (PI * den * den * max(.001, g)));
}

float3 lighting(MaterialSurface s, float3 p, float3 view, float d)
{
    let n = s.normal;
    let base = s.base_color.rgb;
    let hemi = lerp(float3(.21, .32, .29), float3(.51, .74, 1.), n.y * .5 + .5) * 1.07;
    let gi = indirect(p + n * .28);
    let ambient = (hemi * .89 + gi) * s.occlusion * ambient_scale(p);
    let vis = visibility(p, n, d);
    let nl = dot(n, get_sun());
    let trans = transmission();
    let f = (s.ior - 1.) / (s.ior + 1.);
    let rough = max(.075, s.roughness);
    var diffuse = ambient + get_solar() * vis * (saturate(nl) + trans * saturate(-nl));
    var gloss = get_solar() * vis *
                (specular(n, view, get_sun(), rough, f * f) * s.specular +
                 s.clearcoat * specular(n, view, get_sun(), s.coat_roughness, .04));
    for (var j = 0u; j < min(get_MAX_LIGHTS(), get_LIGHT_COUNT()); j++)
    {
        let lamp = lamps[j];
        let delta = lamp.pos.xyz - p;
        let r2 = dot(delta, delta);
        let x = r2 / (lamp.pos.w * lamp.pos.w);
        if (x >= 1.)
        {
            continue;
        }
        // Keep the zero-distance case finite without changing which fragments
        // enter the lighting branch at the edge of a light volume.
        let l = delta * rsqrt(max(r2, 1e-16));
        let power = lamp.energy.rgb *
                    (lamp.energy.w * (1. - x * x) * (1. - x * x) / (r2 + lamp.shape.x * lamp.shape.x));
        diffuse += power * (saturate(dot(n, l)) + trans * saturate(-dot(n, l))) * .72;
        if (lamp.shape.y > 0.)
        {
            let blur = lamp.shape.x * rsqrt(r2 + .01);
            gloss += power * .42 * lamp.shape.y * s.specular *
                     specular(n, view, l, min(1., sqrt(rough * rough + blur)), f * f);
        }
    }
    let delta = get_spot() - p;
    let r = length(delta);
    if (get_HAS_SPOT() && r < get_spot_range() && r > 0.)
    {
        let l = normalize(delta);
        let cone = smoothstep(cos(.31), cos(.10), dot(-l, get_axis()));
        if (cone > 0.)
        {
            let lit = pcf(shadow_pos(p + n * .006 + l * .004, 4u), 4u, 2.);
            let power = get_spot_color() * (get_spot_power() * cone * lit *
                                            pow(1. - pow(r / get_spot_range(), 4.), 2.) / (r * r + .0072));
            diffuse += power * (saturate(dot(n, l)) + trans * saturate(-dot(n, l))) * .72;
            gloss += power * s.specular * specular(n, view, l, max(.16, rough), f * f);
        }
    }
    var rgb = base * diffuse / PI + gloss + s.emission;
    return finish_light(rgb, s, p, view, rough);
}

[shader("fragment")]
float4 reflected(Vary v) : SV_Target0
{
    if (v.p.y < cam.mode.y - .055 || (cam.mode.x == 6. && mirrored_surface()))
    {
        discard;
    }
    let view = normalize(cam.eye.xyz - v.p);
    let d = distance(cam.eye.xyz, v.p);
    let s = surface(v, view, d);
    return float4(fog(lighting(s, v.p, view, d), d, -view), (alpha_blend ? s.base_color.a : 1.));
}

[shader("fragment")]
float4 forward(Vary v) : SV_Target0
{
    let view = normalize(cam.eye.xyz - v.p);
    let d = distance(cam.eye.xyz, v.p);
    let s = surface(v, view, d);
    var rgb = lighting(s, v.p, view, d);
    if (get_HAS_WATER() && mirrored_surface())
    {

        let uv = v.clip.xy * cam.viewport.zw;
        let bend = float2(s.normal.x, -s.normal.z) * .47;
        let plane = cam.mode.z;
        let shift = (plane - v.p.y) * 2. * cam.up.w / max(1., d + 3.);
        let q = uv + bend + float2(0., clamp(shift * .5, -.08, .08));
        let a = secondary.SampleLevel(linear_sampler, q, 0.).rgb;
        let b = planar.SampleLevel(linear_sampler, q, 0.).rgb;
        let pond = 1. - smoothstep(.036, .2, s.roughness);
        let fres = .048 + .92 * pow(1. - saturate(dot(view, s.normal)), 5.);
        let shine = lerp(b, a, cam.mode.w);
        rgb += shine * (fres + .068) * pond * 1.13;
    }
    let depth = clamp(dot(v.p - cam.eye.xyz, cam.fwd.xyz), cam.fwd.w, 3000.);
    return float4(fog(rgb, d, -view), (alpha_blend ? s.base_color.a : depth));
}
