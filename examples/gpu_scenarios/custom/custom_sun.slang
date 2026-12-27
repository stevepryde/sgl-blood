// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 tint; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.emission = p.tint.rgb + (ctx.pixel.y < p.tint.w ? .5 + .5 * ctx.sun_dir : ctx.sun_color);
    s.base_color.rgb = 0.;
    return s;
}
