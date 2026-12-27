// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.custom.x = shader_vertex_0(ctx, 0u).x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.emission = float3(ctx.custom.x);
    if (ctx.uv.x < .5) s.base_color.a = step(.5, ctx.custom.x);
    return s;
}
