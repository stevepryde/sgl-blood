// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams params) {
    return v;
}

// Integral of alternating +1 and -1 tiles. Differencing the endpoints
// averages any number of tiles within a pixel, including at grazing angles.
float2 checker_integral(float2 x) {
    return 1.0 - abs(2.0 * frac(x * 0.5) - 1.0);
}

// Fraction of the pixel footprint inside a band centred at distance zero.
float band(float distance, float half_width) {
    let width = max(fwidth(distance), 0.0001);
    return saturate(0.5 + (half_width - distance) / width)
         - saturate(0.5 + (-half_width - distance) / width);
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams params) {
    let p = ctx.position.xz;
    let tile = p * 8.0;
    let width = max(fwidth(tile), float2(0.0001));
    let sign = (checker_integral(tile + 0.5 * width) - checker_integral(tile - 0.5 * width)) / width;
    let check = saturate(0.5 + 0.5 * sign.x * sign.y);
    let ceramic = lerp(float3(0.054, 0.26, 0.38), float3(0.29, 0.72, 0.75), check);

    // Twelve-fold symmetry lets us evaluate the angle in one quadrant.
    let angle = atan2(abs(p.x), max(abs(p.y), 0.000001));
    let ring = band(length(p) + 0.18 * cos(12.0 * angle) - 2.1, 0.11);
    let border = max(band(abs(p.x) - 3.1875, 0.0625), band(abs(p.y) - 3.1875, 0.0625));
    var o = s;
    o.base_color = float4(lerp(ceramic, float3(0.91, 0.63, 0.24), max(ring, border)), s.base_color.a);
    return o;
}
