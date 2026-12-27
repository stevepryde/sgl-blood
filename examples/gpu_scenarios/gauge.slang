// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 point; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    let wave = shader_vertex_0(ctx, float3(0., -2., -4.), 0.);
    v.position.z += wave.displacement.y;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
