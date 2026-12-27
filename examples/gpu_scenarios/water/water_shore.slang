// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.emission = shader_input_0(min(uint2(ctx.pixel), uint2(22))).xxx;
    return s;
}
