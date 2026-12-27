// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position.z += shader_vertex_0(ctx, 0u).z;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.emission.r = step(-3.75, ctx.position.z);
    return s;
}
