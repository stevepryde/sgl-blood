// SPDX-License-Identifier: MIT OR Apache-2.0
static const float3 extinction = float3(.226, .071, .092);
static const float3 scatter = float3(.008, .109, .135);
static const float OPEN_SWELL = 2.42;
float3 medium(float3 c, float d)
{
    let tr = exp(-extinction * max(d, 0.));
    return c * tr + scatter * (1. - tr) * float3(.74, .87, 1.26);
}

// Ten pairs of swell and chop frequencies cover the geometric wave band.
static const int WAVE_BANDS = 10;
float3 wave(float2 x)
{
    let t = cam.eye.w;
    let swell = swell_at(x);

    var result = float3(0.);
    for (var i = 0; i < WAVE_BANDS; i++)
    {
        let j = float(i);
        let a = 2.4 * j - .96;
        let dir = float2(cos(a), sin(a));
        let k = .32 * exp2(.39 * j);
        let q = k * dot(dir, x) + t * sqrt(k * 9.81);
        let amp = OPEN_SWELL * .19 * exp2(-.51 * j) * swell;
        result += float3(sin(q), -dir * k * cos(q)) * amp;
        let small = 1.55 * exp2(.37 * j);
        let phase = small * dot(dir, x) + t * sqrt(9.81 * small);
        result += float3(sin(phase), -dir * small * cos(phase)) * (.08 * .199 * exp2(-.46 * j));
    }
    return result + local_wave(x, t);
}

struct Ocean
{
    float4 clip : SV_Position;
    centroid float3 p : TEXCOORD0;
    centroid float2 slope : TEXCOORD1;
};

[shader("vertex")]
Ocean ocean(uint id : SV_VertexID)
{
    let k = float2(float(id % get_GRID_WIDTH()), float(id / get_GRID_WIDTH())) - 164.;
    let outer = k - clamp(k, float2(0.), float2(511.));
    let extra = .33 * max(abs(outer) - 120., float2(0.));
    let x = get_water_origin() + (k + .5 + 2. * outer) * .1875 + sign(outer) * extra * extra * extra;
    let w = wave(x);
    let p = float3(x.x, w.x, x.y);
    return Ocean(project(p), p, w.yz);
}

[shader("fragment")]
float4 water(Ocean v) : SV_Target0
{
    let uv = v.clip.xy * cam.viewport.zw;
    let x = v.p.xz;
    let t = cam.eye.w;
    let ray = normalize(v.p - cam.eye.xyz);
    let dist = distance(v.p, cam.eye.xyz);
    let swell = swell_at(x);
    let pixel = max(length(ddx(x)), length(ddy(x)));
    let fine = ripples(x, t, pixel);
    let slope = v.slope + fine.xy * .81;
    let n = normalize(float3(slope.x, 1., slope.y));
    let facing = saturate(-dot(ray, n));
    let depth = clamp(dot(v.p - cam.eye.xyz, cam.fwd.xyz), cam.fwd.w, 3000.);
    let uv0 = scene.SampleLevel(linear_sampler, uv, 0.);
    let thickness = max(0., uv0.a - depth);
    let refraction = (refract(ray, n, 1. / 1.333) - ray);
    let delta = float2(dot(cam.right.xyz, refraction), -dot(cam.up.xyz, refraction));
    let edge = min(uv, 1. - uv);
    let offset_uv = delta * min(.20, thickness * .37 / max(dist, 1.));
    let bend = uv + offset_uv * smoothstep(float2(0.), float2(.31), edge);
    let bent = scene.SampleLevel(linear_sampler, bend, 0.);
    let bottom = (bent.a > depth ? bent : uv0);
    let d = max(0., bottom.a - depth) * length(direction(uv));
    var jade = medium(bottom.rgb, d);
    jade = lerp(jade, float3(.005, .045, .068), smoothstep(15., 50., d) * .84);
    let lit = visibility(v.p, float3(0, 1, 0), dist);
    let caustic = caustic_lines(v.p + refract(ray, n, 1. / 1.333) * min(5., d), t);
    jade += float3(.006, .074, .056) * lit * (.6 + 2.3 * caustic) * (1. - exp(-d * .36));
    let r = reflect(ray, n);
    let distortion = float2(dot(r, cam.right.xyz), -dot(r, cam.up.xyz));
    let flat_dir = reflect(ray, float3(0, 1, 0));
    let offset = distortion - float2(dot(flat_dir, cam.right.xyz), -dot(flat_dir, cam.up.xyz));
    let shift = offset * float2(.31, .45) + float2(0., v.p.y / max(2., dist));
    let mirror_uv = uv + shift * smoothstep(float2(0.), float2(.28), edge);
    let mirror = planar.SampleLevel(linear_sampler, clamp(mirror_uv, float2(0.), float2(1.)), 0.).rgb;
    let fres = .058 + .93 * pow(1. - facing, 5.);
    let crest = smoothstep(.045, .51, v.p.y);
    let sunlit = pow(max(0., dot(r, get_sun())), lerp(950., 175., swell));
    var rgb = lerp(jade, mirror, lerp(fres, .45 + .54 * fres, swell)) + lit * get_solar() * sunlit * .47;
    rgb += float3(.016, .31, .23) * crest * (.19 + 1.7 * pow(max(0., dot(ray, get_sun())), 4.)) * (1. - fres);
    let shore = coast_distance(x);
    let churn = churn_at(x);
    let drift = x + float2(-.34, .47) * t;
    let froth = clouds(drift * 1.43 + v.p.y);
    let lace = weather_noise(drift * 7.4 + froth * 3.6);
    let foam = max((1. - smoothstep(.12, 1.12, shore)) * .31, 1. - smoothstep(1.8, 5.3, churn + froth * 1.5));
    let wash = max(whitewash(x, t, swell, dist), max(foam, crest * smoothstep(.28, .52, length(slope))) *
                                                     smoothstep(.28, .86, froth + .35 * lace));
    rgb = lerp(rgb, float3(.74, .94, .98) * (.51 + lit * .84 + .41 * lace), wash * .94);
    if (dot(ray, n) > 0. && cam.eye.y < .08)
    {
        let window = smoothstep(.58, .83, dot(ray, n));
        let underside =
            lerp(float3(.014, .16, .20) + float3(.057, .25, .28) * (froth + .48 * caustic), bent.rgb, window);
        rgb = lerp(rgb, underside, smoothstep(.0, .13, dot(ray, n)) * smoothstep(-.075, .045, -cam.eye.y));
    }
    let horizon = smoothstep(150., 400., dist) * (1. - smoothstep(0., .064, abs(ray.y)));
    return float4(lerp(fog(rgb, dist, ray), float3(.68, .76, .79), .76 * horizon), depth);
}

struct Particle
{
    float4 clip : SV_Position;
    float2 uv : TEXCOORD0;
    float4 color : TEXCOORD1;
    nointerpolation uint kind : TEXCOORD2;
};

[shader("vertex")]
Particle billboard(uint i : SV_VertexID, uint j : SV_VulkanInstanceID)
{
    let s = sprites[j];
    let k = s[1];
    float2 corners[6] = {float2(-1, -1), float2(-1, 1), float2(1, 1),
                         float2(1, 1),   float2(1, -1), float2(-1, -1)};
    let uv = corners[i];
    let a = cos(k.z);
    let b = sin(k.z);
    let delta = mul(k.xy * .5 * uv, float2x2(a, b, -b, a));
    let p = s[0].xyz + cam.right.xyz * delta.x - cam.up.xyz * delta.y;
    return Particle(project(p), uv, s[2], uint(s[0].w));
}

[shader("fragment")]
float4 particle(Particle v) : SV_Target0
{
    return sprite_color(v);
}
