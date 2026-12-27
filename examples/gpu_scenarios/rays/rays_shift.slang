// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 offset; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position.y += saturate(ctx.time) * (p.offset.y + ctx.instance.x * v.position.x);
    v.position.z += p.offset.z;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
