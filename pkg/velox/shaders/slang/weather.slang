// Adapted from sgl-tech Thalassa, MIT, Copyright (c) 2026 Steve Pryde.
// See THIRD_PARTY_NOTICES.txt.
float hash2(float2 x)
{
    var q = frac(float3(x.xyx) * float3(.1031, .103, .0973));
    q += dot(q, q.yzx + 33.33);
    return frac((q.x + q.y) * q.z);
}

float weather_noise(float2 x)
{
    let f = frac(x);
    let t = f * f * (3. - 2. * f);
    let p = floor(x);
    return lerp(lerp(hash2(p), hash2(p + float2(1., 0.)), t.x),
                lerp(hash2(p + float2(0., 1.)), hash2(p + float2(1.)), t.x), t.y);
}

// Six noise octaves and eleven capillary bands cover the resolvable spectrum.
static const int CLOUD_OCTAVES = 6;
static const uint RIPPLE_BANDS = 11u;
float clouds(float2 q)
{
    var p = q;
    var f = 0.;
    var w = .5;
    for (var j = 0; j < CLOUD_OCTAVES; j++)
    {
        f += w * weather_noise(p);
        p = mul(p, float2x2(1.74, 1.09, -1.09, 1.74)) + float2(12., 4.);
        w *= .51;
    }
    return f;
}

float caustic_lines(float3 pos, float time)
{
    let q = pos.xz * 1.21 + pos.y * float2(.41, .31);
    let t = time * .36;
    let x = q + .69 * float2(weather_noise(q + t), weather_noise(q.yx - t)) +
            .08 * float2(weather_noise(4.2 * q - t), weather_noise(5. * q.yx + t));
    let z = sin(x.x * 5. + t) + sin(4.6 * x.y - t) + sin(5.4 * (x.x + x.y) + t);
    let fold = sin(8.2 * x.x - 3.1 * x.y - t) + cos(6.3 * x.y + 2.7 * x.x + t);
    return exp(-7. * abs(z)) * (.62 + .38 * cos(fold)) + .42 * exp(-9. * abs(fold));
}

// XY is the resolved slope. Z is the missing mean square slope of
// the filtered cosines, whose full-cycle mean square is one half.
float3 ripples(float2 x, float t, float pixel)
{
    var variance = 0.;
    var ripple = float2(0.);
    for (var i = 0u; i < RIPPLE_BANDS; i++)
    {
        let a = 2.4 * float(i);
        let d = float2(cos(a), sin(a));
        let k = 1.43 * exp2(.58 * float(i));
        let crest = k * dot(x, d) + t * sqrt(9.81 * k) + .71 * sin(dot(x, d.yx) * k * .37 + t * .52);
        let amplitude = .014 - .009 * smoothstep(28., 137., k);
        let resolved = 1. - smoothstep(1.1, 3.14, k * pixel);
        ripple += d * cos(crest) * amplitude * resolved;
        variance += .5 * amplitude * amplitude * (1. - resolved * resolved);
    }
    return float3(ripple, variance);
}
