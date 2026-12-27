// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float3 offset; float angle; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position += p.offset;
    v.position.z += shader_vertex_0(ctx, 0u).x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.normal = float3(sin(p.angle), 0.0, cos(p.angle));
    return s;
}
