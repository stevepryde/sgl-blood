// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

// Read the same cell (4,8) of two independent 128-wide fields.
MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position.z += shader_vertex_0(ctx, 1028u).x + shader_vertex_1(ctx, 1028u).x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
