// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 tint; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.custom.x = v.uv.x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.emission = ctx.custom.x > 0.5 ? p.tint.bgr : p.tint.rgb;
    return s;
}
