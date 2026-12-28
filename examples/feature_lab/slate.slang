// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams params) {
    return v;
}

// Integral of one centimetre of grout per metre of slate. The endpoints
// are relative to the nearest seam so distant pixels can span many tiles.
float2 grout_length(float2 x) {
    return floor(x) * 0.01 + min(frac(x), float2(0.01));
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams params) {
    // Coverage uses the true raster footprint, independent of texture LOD bias.
    let width = max(fwidth(ctx.position.xz), float2(0.0001));
    let p = frac(ctx.position.xz + 0.005);
    let edge = saturate((grout_length(p + 0.5 * width) - grout_length(p - 0.5 * width)) / width);
    let grout = edge.x + edge.y - edge.x * edge.y;
    var o = s;
    o.base_color = float4(lerp(s.base_color.rgb, float3(0.04, 0.056, 0.072), grout), s.base_color.a);
    // A partly covered pixel still reflects from the polished tile.
    // Scale its response by coverage. Blending in a second roughness
    // would switch the whole pixel to the environment at the SSR cutoff.
    o.metallic *= 1.0 - grout;
    o.specular *= 1.0 - grout;
    o.occlusion *= 1.0 - grout;
    return o;
}
