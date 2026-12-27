// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 gain_cut; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.base_color.rgb *= p.gain_cut.x * (1.0 + ctx.instance.y);
    float key = ctx.uv.x < 0.5 ? 0.0 : 1.0;
    s.base_color.a = key < max(p.gain_cut.y,ctx.instance.x) ? 0.0 : 1.0;
    return s;
}
