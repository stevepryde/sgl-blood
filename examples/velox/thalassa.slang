// Thalassa Sanctum. Adapted from sgl-tech, MIT, Copyright (c) 2026 Steve Pryde.
// See LICENSE-Thalassa. The example owns every location and material ID.
// Implements the callbacks in pkg/velox/shaders/slang/style.slang.

// Signed relief across the sunward rim and the opposite inner wall.
float crater(float2 q)
{
    let cell = floor(q);
    let center = .29 + .42 * float2(hash2(cell), hash2(cell + 2.9));
    let delta = frac(q) - center;
    let d = length(delta) / (.085 + .15 * hash2(cell + 17.));
    let rim = exp(-43. * (d - 1.) * (d - 1.));
    let slope = dot(delta, float2(-.81, .58)) / max(.001, length(delta));
    return (.23 + .29 * slope) * rim - (.23 + .16 * slope) * (1. - smoothstep(.49, 1., d));
}

float3 satellite(float3 sky, float3 ray, float3 axis, float radius, bool rings)
{
    if (dot(ray, axis) < .8)
    {
        return sky;
    }
    let right = normalize(cross(axis, float3(0., 1., 0.)));
    let up = cross(right, axis);
    let p = float2(dot(ray, right), dot(ray, up)) / radius;
    let r = length(p);
    if (r > (rings ? 2.4 : 1.05))
    {
        return sky;
    }
    var c = sky;
    if (r < 1.05)
    {
        let h = sqrt(max(0., 1. - r * r));
        let q = p + float2(.28, -.19) * h + axis.xy;
        let mare = smoothstep(.32, .68, clouds(q * 4.9));
        let relief = crater(q * 6.7) + .46 * crater(q * 14.3);
        let albedo = max(.11, .28 + .65 * mare + .21 * weather_noise(q * 46.) + relief);
        let mu = dot(float3(p, h), normalize(float3(-.7, .48, .38)));
        let day = smoothstep(-.042, .069, mu) * (.21 + 1.73 * max(0., mu));
        let night = float3(.075, .13, .22) + .28 * sky;
        let ice = night + float3(.69, .83, 1.) * albedo * (day + .095);
        let lit_limb = smoothstep(-.15, .45, mu);
        let limb_fade = 1. - smoothstep(.995, 1.045, r);
        let limb = float3(.12, .26, .47) * exp(-32. * abs(1. - r)) * lit_limb * limb_fade;
        c = lerp(sky, ice, 1. - smoothstep(.991, 1.006, r)) + limb;
    }
    if (rings)
    {
        let q = mul(p, float2x2(.937, -.35, .35, .937));
        let u = length(q * float2(1., 5.1));
        let span = smoothstep(1.21, 1.34, u) * (1. - smoothstep(2.19, 2.33, u));
        let gap = smoothstep(.026, .088, abs(u - 1.85));
        let bands = .73 + .21 * cos(24. * u) + .06 * cos(47. * u);
        let front = (q.y < 0. ? 1. : smoothstep(.98, 1., r));
        c += float3(1.32, 1.21, 1.05) * front * span * bands * gap;
    }
    return c;
}

float3 sky_layer(float3 base, float3 ray)
{

    if (ray.y <= .04)
    {
        return base;
    }
    let east = normalize(float3(.109, .366, -1.));
    let west = normalize(float3(-.259, .345, 1.));
    var sky = satellite(base, ray, east, .054, false);
    sky = satellite(sky, ray, normalize(float3(-.226, .29, -1.)), .019, true);
    sky = satellite(sky, ray, west, .139, false);

    let p = ray.xz / (ray.y + .09) * 1.81 + cam.eye.w * .003;
    let vapor = clouds(p * 3.9 + cam.eye.w * .006);
    let q = p + vapor * .23;
    let billow = 1. - abs(2. * weather_noise(q * 13. + vapor) - 1.);
    // Broad breaks in the cloud deck leave moving wisps across both moons.
    let opening = max(smoothstep(.971, .998, dot(ray, east)), smoothstep(.931, .996, dot(ray, west)));
    let cover = clouds(q) + .28 * (vapor - .5) + .072 * (billow - .5) - .22 * opening;
    let toward = get_sun().xz;
    let near = clouds(q + .096 * toward);
    let far = clouds(q + .27 * toward);
    let rim = max(0., cover - near) + .42 * max(0., near - far);
    let light = smoothstep(.25, .74, .57 * cover + .43 * vapor + .94 * rim - .36 * (far - .5));
    let cloud = lerp(float3(.22, .32, .49), float3(3.24, 2.83, 2.29), light);
    let forward = pow(max(0., dot(ray, get_sun())), 6.);
    let lining = float3(1., .71, .37) * rim * (.93 + 5.4 * forward);
    let opacity = .79 * smoothstep(.39, .74, cover);
    let color = lerp(sky, cloud + lining, opacity);
    return lerp(base, color, smoothstep(.04, .13, ray.y));
}

float coast_distance(float2 x)
{
    return 16. * coast.SampleLevel(linear_sampler, (x + float2(176., 256.)) / 320., 0.).x;
}

float whitewash(float2 x, float t, float swell, float dist)
{
    // Headlands flanking the lagoon also face open water on their outer sides.
    let exposure = max(swell, smoothstep(42., 77., abs(x.x)));
    if (exposure <= 0.)
    {
        return 0.;
    }
    let d = coast_distance(x);
    let falls = float2(abs(x.x) - 16., x.y + 95.6);
    let r2 = dot(falls, falls);
    if (d > 6.5 && r2 > 81.)
    {
        return 0.;
    }
    let detail = 1. - smoothstep(26., 135., dist);
    let phase = t * (6.2831853 / 48.);
    let drift = float2(cos(5. * phase), sin(5. * phase));
    let eddy = lerp(.52, clouds(.83 * x + .51 * drift), .35 + .65 * detail);
    let surge = sin(12. * phase + 1.45 * d + 4. * eddy + dot(x, float2(.31, -.42)));
    let reach = d - .65 * surge - 2.1 * (eddy - .5);
    let wash = 1. - smoothstep(.45, 4.5, reach);
    let plunge = exp(-.086 * r2);
    let froth = lerp(.5, weather_noise(3.4 * x + 2.6 * eddy - drift), detail);
    let lace = (1. - smoothstep(.02, .18 + .16 * (1. - detail), abs(froth - .5))) * detail;
    let body = smoothstep(.36, .86, eddy + .28 * lace + .15 * froth + .18 * plunge);
    return exposure * max(wash, plunge) * body;
}

float filter_roughness(float r, float v)
{
    return sqrt(sqrt(r * r * r * r + v));
}
// A simplex corner contributes a C2 height and its analytic XYZ gradient.
// Differencing the final height in screen quads gave adjacent pixels the
// same slope, especially conspicuous in the wet, grazing highlights.
float4 corner(float3 cell, float3 d)
{
    var h = frac(cell * float3(.1031, .11369, .13787));
    h += dot(h, h.yzx + 33.33);
    let g = normalize(frac((h.xxy + h.yzz) * h.zyx) * 2. - .999);
    let a = max(0., .5 - dot(d, d));
    let v = dot(g, d);
    return a * a * a * float4(a * v, a * g - 8. * v * d);
}

float4 mineral(float3 p, float3 scale, float pixel)
{
    let q = p * scale;
    let cell = floor(q + dot(q, float3(1. / 3.)));
    let d = q - cell + dot(cell, float3(1. / 6.));
    let order = step(d.yzx, d);
    let i = min(order, 1. - order.zxy);
    let j = max(order, 1. - order.zxy);
    let v = corner(cell, d) + corner(cell + i, d - i + 1. / 6.) + corner(cell + j, d - j + 1. / 3.) +
            corner(cell + 1., d - .5);
    let bandwidth = pixel * max(max(scale.x, scale.y), scale.z);
    return float4(.5, 0., 0., 0.) + v * float4(1., scale) * (32. * (1. - smoothstep(.14, .58, bandwidth)));
}

float3 rock_normal(float3 n, float3 slope)
{
    let tangent = slope - n * dot(n, slope);
    return normalize(n - tangent * rsqrt(1. + dot(tangent, tangent)));
}
// Surface gradient of a height in metres. The two screen derivatives span
// the triangle regardless of its UV seams, winding or orientation.
float3 relief(SurfaceContext ctx, float3 n, float2 gradient)
{
    let x = ctx.position_dx;
    let y = ctx.position_dy;
    let a = cross(y, n);
    let b = cross(n, x);
    let det = dot(x, a);
    let slope = sign(det) * (a * gradient.x + b * gradient.y) / max(abs(det), 1e-10);
    return normalize(n - slope * rsqrt(1. + dot(slope, slope)));
}

float spray(float2 uv, float t)
{
    let q = float2(uv.x * 8., uv.y * 6. - t * 2.61);
    let curl = clouds(q * float2(.56, 1.3)) - .5;
    let flow = q + float2(curl * (.56 + uv.y * 2.2), curl * .57);
    let veins = clouds(flow * float2(2.1, .61));
    let strands = weather_noise(flow * float2(12., 2.4));
    let billow = weather_noise(flow * float2(.43, 3.7));
    return clamp(.82 * veins + .34 * strands + .38 * billow + .34 * curl - .23, .015, 1.);
}

float3 ray_color(float2 uv, float4 state, float t)
{
    if (state.w > 0.)
    {
        let a = spray(uv, t);
        return state.xyz * a * (.38 + .82 * a);
    }
    // Exported V runs from one at the root to zero at the tip.
    let growth = 1. - uv.y;
    if (state.w < 0.)
    {
        let veins = weather_noise(float2(uv.x * 8., growth * 4.));
        let tip = smoothstep(.64, 1., growth + .072 * (veins - .5));
        // 9 exact cycles per 48 s tour so the bioluminescent pulse wraps cleanly.
        let pulse = 1. + .092 * sin(t * 1.1780972 - 3.6 * growth + veins);
        let light = (.29 + .42 * growth + 2.17 * tip) * pulse;
        return state.xyz * light * lerp(float3(1.), float3(1.11, 1.21, 1.06), tip);
    }
    // Only the underside and outer lip of each cap carry a gill material.
    let gill = pow(abs(sin(uv.x * 87.9646)), 6.);
    let rim = smoothstep(.18, .39, growth);
    return state.xyz * (.48 + .41 * gill + .42 * rim + .17 * exp(-14. * growth));
}
// The nearest hexagonal cell is in the 3 by 3 neighborhood.
static const int CELL_RADIUS = 1;
float3 column_joint(float2 x)
{
    var near = float3(8.);
    var next = near;
    for (var j = -CELL_RADIUS; j <= CELL_RADIUS; j++)
    {
        for (var i = -CELL_RADIUS; i <= CELL_RADIUS; i++)
        {
            let k = float2(float(i), float(j));
            let cell = floor(x) + k;
            let seed = float2(hash2(cell), hash2(cell + 8.21));
            let d = frac(x) - k - .17 - .66 * seed;
            let r = float3(length(d), d);
            next = (r.x < next.x ? (r.x < near.x ? near : r) : next);
            near = (r.x < near.x ? r : near);
        }
    }
    let gap = next.x - near.x;
    let grad = next.yz / max(.01, next.x) - near.yz / max(.01, near.x);
    return float3(gap, grad * smoothstep(0., .065, gap));
}

MaterialSurface rock(MaterialSurface s, SurfaceContext ctx)
{
    var o = s;
    let pos = ctx.position;
    let n = ctx.geometry_normal;
    let pixel = ctx.world_pixel_size;
    let q = pos + float3(.092 * pos.y, .114 * pos.z - .079 * pos.x, .048 * pos.y);
    let coarse = mineral(q, float3(.49, .16, .44), pixel);
    let medium = mineral(q, float3(1.74, 1.18, 1.81), pixel);
    let fine = mineral(q, float3(6.9), pixel);
    let micro = mineral(q, float3(24.), pixel);
    let fbm = .29 * coarse + .141 * medium + .052 * fine;
    let warp = fbm.x - .2415;
    let column = column_joint(.67 * q.xz + float2(warp, -.69 * warp));
    let flutes = mineral(q, float3(3.2, .36, 3.4), pixel);
    let block = coarse.x;
    let chips = medium.x;
    let grit = fine.x;
    let grain = micro.x;
    let flute = flutes.x;
    let layer = frac(.49 * q.y + .38 * block + warp) - .5;
    let strata = abs(layer);
    let split = exp(-12. * column.x);
    let seam = exp(-28. * strata) * smoothstep(.12, .61, block);
    let crack = max(split, seam);
    let ledge = exp(-7. * strata);
    let joint = .67 * float3(column.y, 0., column.z) + fbm.yzw * (column.y - .69 * column.z);
    let bedding = float3(0., .49, 0.) + .38 * coarse.yzw + fbm.yzw;
    let veins = joint * (1.12 * split + .46 * exp(-4.1 * column.x)) +
                bedding * (.64 * ledge + 1.53 * seam) * layer * rsqrt(.0009 + layer * layer);
    let slope = veins * (1. - smoothstep(.027, .21, pixel)) + .21 * coarse.yzw + .098 * medium.yzw +
                .084 * flutes.yzw + .019 * fine.yzw + .004 * micro.yzw;

    // Evaluate spray along the falling sheets, from the pool to the lip.
    // In the outer pair the curtain runs along X instead of Z.
    let h = clamp(pos.y, 0., 26.);
    let inner = float2(abs(pos.x) - 16. - .45 * h, pos.z + (pos.x > 0. ? 42. : 61.));
    let outer = float2(pos.z + 95.6 - .49 * h, abs(pos.x) - 16.);
    let distance_to_fall = min(length(inner), length(outer));
    let spray = (1. - smoothstep(3.8, 6.6, distance_to_fall + 1.6 * (flute - .5))) *
                (1. - smoothstep(24., 27., pos.y));
    let wet = max(spray, 1. - smoothstep(3., 3.65, pos.y - .64 * flute - .39 * split));
    let colony = .53 * block + .27 * chips + .2 * grit;
    let pocket = smoothstep(.45, .72, colony + .28 * crack);
    let moss = smoothstep(.49, .84, n.y * .77 + .58 * pocket + .18 * (grain - .5)) *
               smoothstep(.03, .38, n.y) * (1. - wet);

    let flecks = .76 * (chips - .5) + .52 * (flute - .5) + .83 * (grit - .5) + .39 * (grain - .5);
    let slate = clamp(s.base_color.rgb * (.68 + .56 * block + flecks), float3(.025), float3(.065));
    let velvet =
        lerp(float3(.009, .028, .014), float3(.047, .078, .017), colony) * (.21 + .83 * grit + .61 * grain) +
        float3(.024, .037, .006) * smoothstep(.61, .87, grain);
    // The lips shade the interior of narrow joints even in direct sun.
    let cavity = 1. - .62 * crack - .21 * ledge;
    o.base_color = float4(lerp(slate * (1. - .55 * wet) * cavity, velvet, moss), 1.);
    o.occlusion = s.occlusion * (1. - .86 * crack) * (.36 + .41 * chips + .23 * flute);
    let dry = clamp(s.roughness + .14 * (grit - .5), .62, .85);
    // Fold subpixel slope energy into the specular lobe as each band
    // drops out. Keep the broad reflected sky on the splash line.
    let distant = smoothstep(5., 81., ctx.view_depth);
    let variance =
        .023 * smoothstep(.002, .024, pixel) + .049 * smoothstep(.021, .11, pixel) + .036 * distant;
    // SGL adds variance to squared GGX alpha. Convert the slope
    // spread above from alpha to alpha squared.
    let film = .104 + .139 * flute + .045 * crack;
    let wet_rough = filter_roughness(film, variance * (2. * film * film + variance));
    o.roughness = lerp(lerp(dry, wet_rough, wet), .88 + .08 * grit, moss);
    o.specular = lerp(.46, .98 - .27 * distant, wet) * (1. - moss);
    o.ior = lerp(1.51, 1.333, wet);
    let facets = rock_normal(n, slope * (.93 - .44 * distant) * (1. - .23 * wet));
    o.normal = normalize(lerp(facets, s.normal, (.21 - .1 * wet) * (1. - .66 * distant)));
    return o;
}

MaterialSurface trail(MaterialSurface s, SurfaceContext ctx, out float3 heights)
{
    var o = s;
    let n = ctx.geometry_normal;
    let pos = ctx.position;
    let top = smoothstep(.93, .999, n.y);
    // Roughness encodes the pool in the baked material. Only the flat crown
    // retains standing water. Damp edges keep their porous normals.
    let pool = top * (1. - smoothstep(.042, .22, s.roughness));
    let grain = 1. - smoothstep(.002, .009, ctx.world_pixel_size);
    let grit = lerp(.5, weather_noise(pos.xz * 137. + pos.y), grain);
    let pore = smoothstep(.61, .92, grit);
    let patina = weather_noise(pos.xz * 5.3 + .4 * grit);
    let moss = (1. - top) * smoothstep(.38, .78, patina + .19 * pore);
    let basalt = lerp(s.base_color.rgb, float3(.014, .039, .009) * patina, moss);
    o.base_color = float4(basalt * lerp(.79 + .39 * grit - .43 * pore, .53, pool), 1.);
    o.occlusion = s.occlusion * (.46 + .54 * top) * (1. - .47 * pore * (1. - pool));
    // A fading ring stays inside its cell, with staggered impacts in the mist.
    // 30 exact cycles per 48 s tour (30/48 = 0.625) so raindrop rings wrap cleanly.
    let tile = pos.xz * 4.3;
    let seed = hash2(floor(tile));
    let age = frac(.625 * ctx.time + seed);
    let r = length(frac(tile) - .36 - .28 * float2(seed, hash2(floor(tile) + 4.9)));
    let front = r - .34 * age;
    let ring = sin(109. * front) * exp(-630. * front * front) * age * (1. - age) * grain;
    heights = float3(-.0014 * pore, .00019 * ring, pool);
    o.roughness = lerp(lerp(max(.23, s.roughness), .94, moss), clamp(s.roughness, .015, .035), pool);
    o.specular = 1. - moss;
    o.ior = lerp(s.ior, 1.333, pool);
    return o;
}

MaterialSurface bed(MaterialSurface s, SurfaceContext ctx)
{
    var o = s;
    let pos = ctx.position;
    let area = smoothstep(.16, .84, -pos.y) * (1. - smoothstep(12., 38., ctx.view_depth));
    let lines = caustic_lines(pos, ctx.time);
    let rock = 1. - smoothstep(.14, .32, ctx.color.r);
    let n = ctx.geometry_normal;
    let pixel = ctx.world_pixel_size;
    let coarse = mineral(pos, float3(5.1, 2.6, 4.2), pixel);
    let medium = mineral(pos, float3(13.), pixel);
    let fine = mineral(pos, float3(48.), pixel);
    let crag = coarse.x;
    let crust = medium.x;
    let grit = fine.x;
    let pit = smoothstep(.58, .83, grit + .12 * crag);
    let joint = exp(-26. * abs(crag + .11 * crust - .55));
    let algae = smoothstep(.48, .76, .58 * crag + .42 * crust + .21 * n.y + .18 * joint);
    let crystal = smoothstep(.69, .88, grit) * smoothstep(.37, .76, crust);
    let stone = float3(.063, .072, .056) * crystal +
                lerp(float3(.027, .036, .042), float3(.094, .148, .041), algae) * (.11 + 1.41 * crust) *
                    (.35 + 1.21 * grit) * (1. - max(.63 * pit, .74 * joint));
    let slope = .032 * coarse.yzw + .012 * medium.yzw + .003 * fine.yzw;
    let detail = 1. - smoothstep(8., 37., ctx.view_depth);
    o.normal = normalize(lerp(s.normal, rock_normal(n, slope * detail), rock * .91));
    o.roughness = lerp(s.roughness, .52 + .34 * algae + .09 * (1. - detail), rock);
    o.occlusion *= 1. - rock * max(.68 * pit, .84 * joint);
    let sand = lerp(s.base_color.rgb, float3(.016, .048, .055), smoothstep(55., 69., -pos.z));
    o.base_color =
        float4(lerp(sand, stone, rock) *
                   (float3(1.) + area * lines * lerp(float3(5.3, 4.1, 2.3), float3(3.3, 4.6, 3.5), crag)),
               s.base_color.a);
    return o;
}

MaterialSurface flow(MaterialSurface s, SurfaceContext ctx, float4 tint)
{
    var o = s;
    let t = ctx.time;
    let veil = ctx.color.r;
    let uv = ctx.uv;
    let f = spray(uv + float2(ctx.color.g * 1.57, 0.), t);
    let along = float2(uv.x * 6. + ctx.color.g * 17., uv.y * 13. - t * 4.4);
    let curl = weather_noise(along) - .5;
    let ragged = weather_noise(along * float2(4.9, 3.7) + curl * 2.1);
    let fringe = min(uv.x, 1. - uv.x);
    let spray_width = .14 * curl + .082 * (ragged - .5) + .045 * veil;
    let edge = smoothstep(.0, .081, fringe) * smoothstep(-.046, .31, fringe - spray_width);
    let eddy = weather_noise(along.yx * 2.6 + float2(curl, ragged) * 2.7 + t * .47);
    let vapour = (1. - smoothstep(.05, .32, fringe)) * (.61 * ragged + .39 * eddy);
    let thread = weather_noise(along * float2(24., .77) + float2(1.84 * curl + .39 * eddy, ragged));
    let strands = smoothstep(.52, .89, thread) * (1. - smoothstep(.025, .12, ctx.world_pixel_size));

    var air = clamp(f * .81 + veil * .15 + .17 * uv.y + .24 * strands, 0., 1.);
    var alpha = edge * smoothstep(.11 + .32 * veil, .69 + .25 * veil, f) * (1. - veil * .18);
    alpha = lerp(alpha, .39 * edge, veil * vapour) + .11 * strands * edge * (1. - alpha);
    air = lerp(air, .94, .51 * vapour);
    // Dissolve the falling water in the churn. The reflected stream must
    // not continue beneath the surface as a sharp, inverted fringe.
    alpha *= smoothstep(0., .34 + .22 * f, ctx.position.y);
    if (ctx.color.b < .5)
    {
        let d = length((uv - .5) * 2.);
        let q = ctx.position.xz;
        let crest = clouds(q * 1.67 + float2(t * .16, -t * .26));
        let lace = weather_noise(q * 11. + crest * 3. + t * .46);
        let ring = sin(d * 39. - t * 4.3 + crest * 11.);
        air = clamp(.36 + .56 * crest + .37 * lace, 0., 1.);
        let reach = (ctx.position.y > 4. ? .54 : .94);
        alpha =
            (1. - smoothstep(.27, reach, d)) * smoothstep(.2, .72, crest + .41 * lace + .18 * ring + .36 - d);
    }
    if (ctx.color.b > .5 && ctx.position.y > 6.)
    {
        // Separate the two cascades with a turbulent, broken shelf lip.
        let lip = 1. - uv.y;
        let spray_edge = 1. - smoothstep(.008, .15, lip + .043 * curl);
        alpha *= smoothstep(.0, .039, lip) * (1. - spray_edge * (1. - f * ragged));
        air *= 1. - .23 * spray_edge;
    }
    // Clear strands let the background through the sheet.
    alpha *= lerp(.78, 1., smoothstep(.32, .83, air));
    let rim = ctx.color.b * vapour * (.33 + .67 * strands) * (.4 + max(0., dot(-ctx.view, get_sun())));
    let base_foam = lerp(float3(.058, .17, .19), float3(.86, .94, .96), air * air);
    o.base_color = float4(base_foam + float3(.24, .15, .06) * rim, alpha);
    o.roughness = .13 + air * .46;
    o.emission = tint.xyz * air * (.38 + .82 * air);
    return o;
}

MaterialSurface bark(MaterialSurface s, SurfaceContext ctx)
{
    var o = s;
    let q = ctx.uv;
    let fleck = lerp(weather_noise(q * float2(114., 97.)), .5, smoothstep(.004, .021, ctx.world_pixel_size));
    let growth = weather_noise(q * float2(13., 6.) + .52 * fleck);
    let moss = smoothstep(.29, .81, ctx.geometry_normal.y) * smoothstep(.33, .67, growth + .26 * fleck);
    let lichen = lerp(float3(.017, .039, .009), float3(.087, .125, .021), fleck);
    let grain = weather_noise(q * float2(82., 19.) + .63 * fleck);
    let wood = s.base_color.rgb * float3(1.11, 1.03, .96) * lerp(.84, 1.16, grain);
    o.base_color = float4(lerp(wood, lichen, moss), 1.);
    o.specular = .29 * (1. - moss);
    o.roughness = lerp(clamp(s.roughness, .68, .88), .94, moss);
    return o;
}

MaterialSurface wax(MaterialSurface s, SurfaceContext ctx, out float3 heights)
{
    var o = s;
    let q = ctx.uv * float2(49., 73.);
    let cell = floor(q);
    let seed = hash2(cell);
    let center = .21 + .58 * float2(hash2(cell + 13.4), hash2(cell + 39.5));
    let r = length(frac(q) - center);
    let resolved = 1. - smoothstep(.001, .005, ctx.world_pixel_size);
    let bead = resolved * (1. - smoothstep(.024, .08 + .13 * seed, r)) * step(.66, seed);
    let pores = lerp(.5, weather_noise(ctx.uv * float2(176., 138.)), resolved);
    heights = float3(.0017 * bead + .00014 * pores, 0., 0.);
    o.roughness = lerp(clamp(s.roughness + .044 * (pores - .5), .18, .32), .055, bead);
    o.coat_roughness = filter_roughness(lerp(.185 + .1 * pores, .06, bead), .0008 * (1. - resolved));
    o.clearcoat = lerp(.23 + .15 * pores, .87, bead);
    return o;
}

MaterialSurface kelp(MaterialSurface s, SurfaceContext ctx)
{
    var o = s;
    let uv = ctx.uv;
    let vein = exp(-94. * abs(uv.x - .5));
    let folds = sin(48. * uv.x + 2.5 * weather_noise(uv * float2(8., 11.)));
    let freckle = smoothstep(.65, .92, weather_noise(uv * float2(23., 145.)));
    let blade = lerp(float3(.31, .51, .24), float3(1.), smoothstep(.03, .79, 1. - uv.y));
    o.base_color = float4(
        s.base_color.rgb * ctx.instance.xyz * blade * (.89 + .12 * folds - .47 * freckle + .38 * vein), 1.);
    o.normal = normalize(s.normal + .14 * folds * float3(.89, .26, .37));
    let rim = pow(1. - clamp(abs(dot(o.normal, ctx.view)), 0., 1.), 3.);
    let edge = smoothstep(.33, .5, abs(uv.x - .5));
    o.roughness = lerp(s.roughness, .32, .38 + .42 * edge);
    o.emission += float3(.17, .24, .093) * rim * (.26 + .74 * edge) * (1. - uv.y);
    return o;
}

MaterialSurface light(MaterialSurface s, SurfaceContext ctx, float4 tint)
{
    var o = s;
    o.emission = ray_color(ctx.uv, tint, ctx.time);
    if (tint.w < 0.)
    {
        let tint = ctx.instance.xyz;
        let branch = max(ctx.color.b, max(ctx.color.r, ctx.color.g));
        o.base_color = float4(lerp(s.base_color.rgb, tint * branch, .64), s.base_color.a);
    }
    return o;
}

// Two waterfall spray volumes and fixed integration samples per shaft.
static const int FALL_COUNT = 2;
static const int AIR_STEPS = 36;
static const int SEA_STEPS = 24;
float3 mist_bow(EffectContext ctx, float3 sun)
{
    let angle = -dot(ctx.ray, sun);
    let above = smoothstep(0., .12, ctx.eye.y);
    if (angle < .69 || angle > .82 || above <= 0.)
    {
        return float3(0.);
    }
    var spray = 0.;
    for (var i = 0; i < FALL_COUNT; i++)
    {
        let center = (i == 1 ? float3(-15.9, 1.08, -61.) : float3(15.9, 1.08, -42.));
        let along = dot(center - ctx.eye, ctx.ray);
        let d = (ctx.eye + ctx.ray * along - center) * float3(.29, .41, .29);
        spray += exp(-dot(d, d)) * smoothstep(-3., 3., along) * smoothstep(-3., 3., ctx.distance - along);
    }
    let band = (angle - float3(.743, .754, .766)) / .017;
    return float3(.11, .091, .078) * exp(-band * band) * spray * above;
}

float3 atmosphere(EffectContext ctx)
{
    var c = float3(0.);
    let ray = ctx.ray;

    let sun = get_sun();
    c += mist_bow(ctx, sun);
    // Integrate light through gaps in the canopy. Points along the same
    // sun ray project onto the same opening, including as the camera moves.
    let above = smoothstep(0., .12, ctx.eye.y);
    if (above > 0. && ctx.eye.z > -54.)
    {
        let span = min(ctx.distance, 30.);
        let phase = pow(max(0., dot(sun, ray)), 3.);
        var beam = 0.;
        for (var i = 0; i < AIR_STEPS; i++)
        {
            let p = ctx.eye + ray * (float(i) + .5) * span / 36.;
            let q = p.xz - sun.xz * (p.y / sun.y);
            let canopy = (p - float3(.7, 3.8, -13.)) * float3(.24, .32, .19);
            let fall = (p - float3(14., 4., -42.)) * float3(.19, .22, .16);
            let air = exp(-dot(canopy, canopy)) + exp(-dot(fall, fall)) * .82;
            let gaps = weather_noise(q * float2(1.62, .78) + float2(0., .038 * ctx.time));
            let leaves = weather_noise(q * float2(4.6, 1.75) + .05 * ctx.time);
            beam += smoothstep(.76, .96, gaps + .11 * leaves) * air * (.32 + .68 * leaves);
        }
        c += float3(1., .71, .39) * beam * span / 36. * (.021 + .218 * phase) * above;
    }
    if (ctx.eye.z > -15.)
    {
        let delta = get_spot() - ctx.eye;
        let z = dot(delta, ray);
        let d = length(delta - z * ray);
        let halo = exp(-d * 2.3) * 1.85 + exp(-d * d * 135.) * 12.;
        c += float3(1., .72, .32) * halo * smoothstep(-1., 1., z) * smoothstep(-5., 0., ctx.distance - z);
    }
    let entry = max(ctx.eye.y, 0.) / max(-ray.y, .00001);
    let exit = (ray.y > 0. ? max(-ctx.eye.y, 0.) / max(ray.y, .00001) : 14.);
    let span = min(min(ctx.distance, 14.), exit) - entry;
    if (span > 0. && ctx.eye.z > -88.)
    {
        var beam = float3(0.);
        let jitter = .5 + .19 * (hash2(floor(ctx.pixel)) - .5);
        for (var i = 0; i < SEA_STEPS; i++)
        {
            let s = entry + (float(i) + jitter) * span / 24.;
            let p = ctx.eye + s * ray;
            let uv = p.xz + p.y * float2(.42, .53);
            let ripples = weather_noise(uv * 1.51 + float2(ctx.time * .41, 0.));
            let focus = smoothstep(.49, .91, weather_noise(uv * 1.04 + float2(0., ripples * .31))) *
                        (.46 + .84 * ripples);
            let scatter = lerp(float3(.044, .34, .33), float3(.37, .51, .36), exp(.85 * min(p.y, 0.)));
            beam += scatter * focus * exp(-.084 * s + .48 * p.y);
        }
        let submerged = smoothstep(0., 1.6, -ctx.eye.y);
        let strength = lerp(.24 * smoothstep(.017, .26, -ray.y), 1., submerged);
        let caustic = ctx.eye.xz + ctx.eye.y * float2(.42, .53);
        let ray_plane = ray.xz + ray.y * float2(.42, .53);
        let ray_dir = ray_plane * rsqrt(max(1e-8, dot(ray_plane, ray_plane)));
        let shaft = weather_noise(ray_dir * float2(19., 27.) + ctx.time * .14 + caustic * .37);
        let fan = smoothstep(.43, .78, shaft) * smoothstep(-.42, .49, ray.y);
        c += beam * span / 24. * strength * (.29 + .56 * fan) * float3(.82, .91, 1.31);
    }
    return c;
}

float3 extra_irradiance(float3 p)
{
    let lagoon = smoothstep(9., 24., -p.z) * exp(-abs(p.y) * .31);
    return float3(.018, .29, .27) * lagoon;
}

float pulse(Emitter e)
{
    return 1. + .09 * sin(cam.eye.w * 1.178 + e.color.w);
}
float3 displace(Vertex v)
{
    let t = cam.eye.w;
    var p = v.p;
    if (mat.x == 11.)
    {
        let curl = sin(v.uv.y * 25. - t * 8. + v.uv.x * 14. + v.color.g * 12.);
        if (v.color.b < .5)
        {
            p.y += .049 * curl + .061 * sin(37. * v.uv.x + t * 6.);
        }
        else
        {
            p.x += .078 * curl;
            p.z += .083 * cos(v.uv.x * 19. + t * 7. + v.uv.y * 21.);
        }
    }
    if (mat.x == 12.)
    {
        p.x += .12 * max(p.y, 0.) * sin(t * 1.65 - 2.3 * p.y);
    }
    return p;
}

MaterialSurface finish_surface(MaterialSurface input, SurfaceContext ctx)
{
    var s = input;
    var heights = float3(0.);
    let variant = uint(mat.x);
    switch (variant)
    {
    case 1u:
    {
        s = rock(s, ctx);
        break;
    }
    case 2u:
    {
        s = trail(s, ctx, heights);
        break;
    }
    case 3u:
    {
        s = bed(s, ctx);
        break;
    }
    case 4u:
    {
        s = bark(s, ctx);
        break;
    }
    case 5u:
    case 6u:
    {
        s = wax(s, ctx, heights);
        break;
    }
    case 7u:
    case 8u:
    {
        let tint = (mat.x == 8. ? float3(.078, 5.69, 7.82) : float3(8.8, 2.62, .115));
        s = light(s, ctx, float4(tint * (1. + .045 * sin(cam.eye.w * 1.178 + ctx.position.z)), 0.));
        break;
    }
    case 9u:
    case 10u:
    {
        s.roughness = .38;
        s.specular = .53;
        s.clearcoat = .23;
        s = light(s, ctx, (mat.x == 10. ? float4(.083, .17, .52, -1.) : float4(1.07, .29, .022, -1.)));
        break;
    }
    case 11u:
    {
        s = flow(s, ctx, float4(.72, .85, .92, 1.));
        break;
    }
    case 12u:
    {
        s = kelp(s, ctx);
        break;
    }
    case 13u:
    {
        s.emission = float3(.011, .001, .024);
        break;
    }
    case 14u:
    {
        s.specular = 0.;
        break;
    }
    case 15u:
    case 16u:
    case 17u:
    {
        s.specular = .36;
        break;
    }
    case 18u:
    {
        s.specular = .43;
        break;
    }
    default:
    {
        break;
    }
    }

    // Evaluate derivatives after the material branches reconverge. The trail
    // mixes the solid and puddle normals. Wax uses only the first height.
    let dx = ddx(heights.xy);
    let dy = ddy(heights.xy);
    if (variant == 2u || variant == 5u || variant == 6u)
    {
        let stone = relief(ctx, s.normal, float2(dx.x, dy.x));
        if (variant == 2u)
        {
            let puddle = relief(ctx, float3(0., 1., 0.), float2(dx.y, dy.y));
            s.normal = normalize(lerp(stone, puddle, heights.z));
        }
        else
        {
            s.normal = stone;
        }
    }

    return s;
}

float3 transmission()
{
    var trans = float3(0.);
    switch (uint(mat.x))
    {
    case 5u:
    {
        trans = .24 * float3(1., .54, .08);
        break;
    }
    case 6u:
    {
        trans = .11 * float3(.36, .75, .53);
        break;
    }
    case 15u:
    {
        trans = .42 * float3(1., .70, .17);
        break;
    }
    case 16u:
    {
        trans = .25 * float3(.51, .81, .29);
        break;
    }
    case 17u:
    {
        trans = .25 * (mat.z > .5 ? float3(.25, .55, .14) : float3(.53, .14, .65));
        break;
    }
    case 18u:
    {
        trans = .31 * float3(.71, .18, .89);
        break;
    }
    default:
    {
        break;
    }
    }
    return trans;
}

float ambient_scale(float3 p)
{
    let canopy = (1. - smoothstep(10., 20., -p.z)) * (1. - smoothstep(4., 8., p.y));
    return 1. - .61 * canopy;
}

float3 finish_light(float3 input, MaterialSurface s, float3 p, float3 view, float rough)
{
    var rgb = input;
    let n = s.normal;
    if (mat.x == 1.)
    {
        let env = reflect(-view, n);
        rgb += lerp(float3(.002, .012, .013), float3(.035, .05, .069), smoothstep(-.45, .8, env.y)) *
               (1. - smoothstep(.15, .49, rough)) * s.occlusion;
    }
    if (p.y < 0.)
    {
        let depth = max(0., -p.y);
        rgb *= lerp(float3(1.), float3(.47, .88, .81), saturate(depth * .4));
        if (mat.x == 9. || mat.x == 10.)
        {
            rgb += s.emission * float3(1.45, .15, 1.3);
        }
    }
    if (mat.x == 2.)
    {
        rgb *= .9;
    }
    return rgb;
}

bool mirrored_surface()
{
    return mat.x == 2.;
}
float swell_at(float2 x)
{
    return smoothstep(62., 110., -x.y);
}
float3 local_wave(float2 x, float t)
{
    let local = 1. - smoothstep(2., 6., distance(x, float2(8., -45.)));
    return local * float3(.029 * sin(dot(x, float2(3.8, 3.1)) + t * 5.2), .04 * cos(3. * x.y + t * 4.),
                          .034 * sin(6. * x.x + t * 5.));
}

float churn_at(float2 x)
{
    return min(distance(x, float2(15.9, -42.)), distance(x, float2(-15.9, -61.)));
}
float4 sprite_color(Particle v)
{
    let r = length(v.uv);
    let x = v.uv.x;
    let y = v.uv.y;
    var a = v.color.a;
    var c = v.color.rgb;
    switch (v.kind)
    {
    case 0u:
    {
        let u = abs(x) * 1.12;
        let edge = .12 - 1.59 * u + 1.66 * u * u - .26 * pow(u, 8.);
        let wing = min(y - edge, edge + (.31 + .26 * u) * (1. - u) - y);
        let body = .10 - length(float2(u, (y - .23) * .33));
        a *= smoothstep(-.05, .05, max(body, wing));
        c = float3(.022, .029, .043) + float3(1., .66, .31) * max(0., 1. - 18. * abs(y - edge));
        break;
    }
    case 1u:
    {
        a *= exp(-21. * r * r) + .18 * exp(-4.6 * r * r);
        break;
    }
    case 2u:
    {
        let h = v.uv + float2(.38, .54);
        a *=
            exp(-190. * (r - .81) * (r - .81)) * (.12 + .43 * pow(abs(y), 4.)) + exp(-42. * dot(h, h)) + .016;
        break;
    }
    case 4u:
    {
        let body = length(float2((x - .11) * 1.51, y * 2.55));
        let tail = abs(y + .12 * sin(cam.eye.w * 14.)) - .86 * max(0., -x - .39);
        a *= max(1. - smoothstep(.81, 1., body), (1. - smoothstep(-.05, .05, tail)) * step(x, -.39));
        c *= .24 + .66 * exp(-31. * (y + .07) * (y + .07));
        break;
    }
    default:
    {
        a *= pow(max(0., 1. - r * r), 2.) *
             (.34 + .63 * weather_noise(v.uv * 5.) + .28 * weather_noise(v.uv * 16.));
        break;
    }
    }
    return float4(c, a * saturate((1. - r) * 12.));
}
