// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 velocity_start; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position += p.velocity_start.xyz * max(0.0,ctx.time - p.velocity_start.w);
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
