// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 shift; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position.x += v.shader_data.x + ctx.instance.x + ctx.time + p.shift.x;
    v.custom.x = v.shader_data.x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.base_color = float4(ctx.instance.y, ctx.custom.x, shader_input_0(0u).x, ctx.instance.w);
    return s;
}
