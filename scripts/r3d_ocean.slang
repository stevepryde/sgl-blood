// SPDX-License-Identifier: MIT OR Apache-2.0
// The packed OceanField has three header vectors followed by four bands
// of 64x64 displacement/gradient pairs. A flat ocean has zero active bands.
float4 sgl_ocean_bilinear(StructuredBuffer<float4> sea, uint base, uint2 cell, float2 t) {
    let next = (cell + 1u) % 64u;
    let top = base + 128u * cell.y;
    let bottom = base + 128u * next.y;
    return lerp(lerp(sea[top + 2u * cell.x], sea[top + 2u * next.x], t.x),
                lerp(sea[bottom + 2u * cell.x], sea[bottom + 2u * next.x], t.x), t.y);
}

OceanSample sgl_ocean_sample(StructuredBuffer<float4> sea, float3 p, float spacing) {
    let tile = sea[0];
    let eye = sea[1];
    let options = asuint(sea[2]);
    var pixel = eye.w;
    if (options.z != 0u) {
        let ray = p - eye.xyz;
        pixel = ray.y != 0. ? dot(ray, ray) * eye.w / max(abs(ray.y), 1e-10) : tile.z;
    }
    let interval = max(pixel, spacing);
    var period = tile.z;
    var displacement = float4(0);
    var gradient = float4(0);
    [unroll] for (uint band = 0u; band < 4u; ++band) {
        let wavelength = period / 8.;
        if (band < options.x && 2. * interval < wavelength) {
            let weight = 1. - smoothstep(.25, .5, interval / wavelength);
            let at = frac((p.xz + tile.xy) / period) * 64.;
            let cell = uint2(at) % 64u;
            let base = 3u + band * 8192u;
            displacement += weight * sgl_ocean_bilinear(sea, base, cell, frac(at));
            gradient += weight * sgl_ocean_bilinear(sea, base + 1u, cell, frac(at));
        }
        period /= 4.;
    }
    // Adapted from Wicked Engine 4323a33, oceanUpdateGradientFoldingCS.hlsl
    // (MIT, pkg/r3d/LICENSE-wicked.txt), using summed analytic derivatives.
    let tx = float3(1. + gradient.y, displacement.w, gradient.z);
    let tz = float3(gradient.z, gradient.x, 1. + gradient.w);
    let area = cross(tz, tx);
    let fold = max(1. - area.y, 0.);
    let normal = area.y > 0. && dot(area, area) > 1e-12 ? normalize(area) : float3(0., 1., 0.);
    let foam = options.y != 0u ? smoothstep(.5, 1., fold) : 0.;
    let offset = displacement.xyz * min(1., tile.w / max(length(displacement.xyz), 1e-10));
    return OceanSample(offset, normal, float2(displacement.w, gradient.x), fold, foam);
}
