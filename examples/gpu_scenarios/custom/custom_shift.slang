// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 tint; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position.x += shader_vertex_0(ctx, 0u).x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
