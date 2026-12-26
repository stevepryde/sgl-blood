// SPDX-License-Identifier: MIT OR Apache-2.0
float interleaved_gradient_noise(float2 p)
{
    let magic = float3(0.06711056, 0.00583715, 52.9829189);
    return frac(magic.z * frac(dot(p, magic.xy)));
}

// Two slices, with three samples in each direction (12 depth samples per pixel).
static const uint AO_DIRECTIONS = 2u;
static const uint AO_STEPS = 3u;
float horizons(float2 px, float z0, float3 p0, float3 n0)
{
    let dims = uint2(cam.viewport.xy);
    let v0 = normalize(-p0);

    // 1. Multi-Scale Horizon-Based GTAO (radius = 1.12 m, 2 directions x 3 steps)
    var ao = 1.0;
    if (z0 < 75.0)
    {
        let radius_m = 1.12;
        // Screen-space pixel radius corresponding to radius_m at depth z0
        let screen_r = clamp(radius_m * cam.up.w * cam.viewport.y * 0.5 / max(z0, 0.25), 4.0, 48.0);
        let jitter = interleaved_gradient_noise(px);
        let step_jitter = interleaved_gradient_noise(px + float2(17.0, 31.0));

        var vis_sum = 0.0;

        for (var dir_i = 0u; dir_i < AO_DIRECTIONS; dir_i++)
        {
            let angle = (float(dir_i) + jitter) * (PI / float(AO_DIRECTIONS));
            let dir_px = float2(cos(angle), sin(angle));
            // Compute slice normal in world space
            let tangent_w = float3(dir_px.x, -dir_px.y, 0.);
            let slice_n = normalize(cross(tangent_w, v0));
            let proj_n = n0 - slice_n * dot(n0, slice_n);
            let proj_n_len = length(proj_n);
            if (proj_n_len < 1e-4)
            {
                vis_sum += 1.0;
                continue;
            }
            let cos_n = clamp(dot(proj_n, v0) / proj_n_len, -1.0, 1.0);
            let proj_t = cross(v0, slice_n);
            let n_angle = sign(dot(proj_n, proj_t)) * acos(cos_n);

            var h_pos = -1.0;
            var h_neg = -1.0;

            for (var s = 1u; s <= AO_STEPS; s++)
            {
                // Quadratic step distribution concentrates samples near crevices (contact detail!)
                let fraction = (float(s) - 0.35 + 0.5 * step_jitter) / float(AO_STEPS);
                let step_px = max(1.5, fraction * fraction * screen_r);

                let offset = dir_px * step_px;
                h_pos = max(h_pos, horizon_sample(px + offset, p0, v0, dims, step_px));
                h_neg = max(h_neg, horizon_sample(px - offset, p0, v0, dims, step_px));
            }

            let h1 = n_angle + max(-acos(clamp(h_neg, -1.0, 1.0)) - n_angle, -PI * 0.5);
            let h2 = n_angle + min(acos(clamp(h_pos, -1.0, 1.0)) - n_angle, PI * 0.5);
            let i1 = -cos(2.0 * h1 - n_angle) + cos_n + 2.0 * h1 * sin(n_angle);
            let i2 = -cos(2.0 * h2 - n_angle) + cos_n + 2.0 * h2 * sin(n_angle);
            vis_sum += proj_n_len * 0.25 * (i1 + i2);
        }

        ao = saturate(vis_sum / float(AO_DIRECTIONS));
        // Slight contrast curve for rich architectural crevice & furniture grounding
        ao = pow(ao, 1.05);
        // Smooth distance fade beyond 55m
        ao = lerp(ao, 1.0, smoothstep(50.0, 72.0, z0));
    }

    return ao;
}

float horizon_sample(float2 px, float3 origin, float3 view, uint2 dims, float step_px)
{
    let q = clamp(int2(px), int2(0), int2(dims) - 1);
    let z = scene.Load(int3(q, 0)).a;
    let ray = float3(((float2(q) + 0.5) * cam.viewport.zw * 2. - 1.) / float2(cam.right.w, -cam.up.w), 1.);
    let delta = ray * z - origin;
    let d2 = dot(delta, delta);
    let cosine = dot(delta, view) * rsqrt(max(d2, 1e-5));
    // 1.12 m radius, same distance and thickness attenuation as the control.
    let falloff = saturate(1.0 - d2 / (1.12 * 1.12));
    let thick = saturate((1.17 - sqrt(d2)) / 0.325);
    return (d2 > 1e-5 ? lerp(-1.0, cosine, falloff * thick) : -1.0);
}

float3 view_pos(int2 q)
{
    let p = clamp(q, int2(0), int2(cam.viewport.xy) - 1);
    let ndc = ((float2(p) + .5) * cam.viewport.zw * 2. - 1.) / float2(cam.right.w, -cam.up.w);
    return float3(ndc, 1.) * scene.Load(int3(p, 0)).a;
}

float3 nearer(float3 a, float3 b)
{
    return (abs(b.z) < abs(a.z) ? b : a);
}

struct EffectContext
{
    float3 eye;
    float3 ray;
    float distance;
    float time;
    float2 pixel;
};

[shader("fragment")]
float4 gtao(Screen s) : SV_Target0
{
    let q = int2(s.uv * cam.viewport.xy);
    let p = view_pos(q);
    let x = int2(2, 0);
    let y = int2(0, 2);
    let dx = nearer(view_pos(q + x) - p, p - view_pos(q - x));
    let dy = nearer(view_pos(q + y) - p, p - view_pos(q - y));
    let n = normalize(cross(dx, dy) + float3(0., 0., -.0000001));
    let ao = horizons(float2(q) + .5, p.z, p, n);
    let ctx = EffectContext(cam.eye.xyz, normalize(direction(s.uv)), length(p), cam.eye.w, s.pos.xy);
    return float4(atmosphere(ctx), ao);
}

float3 meniscus(float2 uv, float3 c)
{
    let wet = 1. - smoothstep(.06, .24, abs(cam.eye.y));
    if (wet <= 0.)
    {
        return c;
    }
    let p = cam.eye.xyz + direction(uv) * cam.fwd.w;
    let t = cam.eye.w;
    let h = p.y - wave(p.xz).x;
    let q = uv * float2(81., 128.) + float2(t * .91, -t * .57);
    let grit = weather_noise(q * 2.6);
    let ripple = weather_noise(q);
    let width = .009 + .006 * ripple;
    let film = wet * (1. - smoothstep(.002, width, abs(h + .003)));
    let bend = film * float2((grit - .5) * .015, .019 + .015 * ripple);
    let color = scene.SampleLevel(linear_sampler, uv + bend, 0.).rgb;
    let glint = pow(grit, 8.) * smoothstep(.54, .93, ripple + .21 * grit);
    let rim = exp(-440. * abs(h - .003));
    let glass = lerp(c, color, .82) * float3(.24, .86, .74) + float3(.014, .099, .084) * ripple +
                float3(.72, .96, .99) * (3.9 * glint + .53 * rim);
    return lerp(c, glass, film);
}

[shader("fragment")]
float4 compose(Screen s) : SV_Target0
{
    let uv = s.uv;
    let raw = scene.SampleLevel(linear_sampler, uv, 0.);
    let ray = direction(uv);
    let fx = mist.SampleLevel(linear_sampler, uv, 0.);
    let e = cam.viewport.zw;
    let around = mist.SampleLevel(linear_sampler, uv + e, 0.).a +
                 mist.SampleLevel(linear_sampler, uv - e, 0.).a +
                 mist.SampleLevel(linear_sampler, uv + float2(e.x, -e.y), 0.).a +
                 mist.SampleLevel(linear_sampler, uv + float2(-e.x, e.y), 0.).a;
    let ao = lerp(1., (fx.a + around) * .2, .76);
    var c = raw.rgb * ao;
    if (get_HAS_WATER() && cam.eye.y < .3)
    {
        let p = cam.eye.xyz + ray * cam.fwd.w;
        let wet = 1. - smoothstep(-.009, .009, p.y - wave(p.xz).x);
        c = lerp(c, medium(c, raw.a * length(ray)), wet);
        c = meniscus(uv, c);
    }
    return float4((c + fx.rgb) * (1. - .51 * dot(uv - .5, uv - .5)), 1.);
}
