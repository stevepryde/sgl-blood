// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

// Translate a card along the camera axis by the height at a fixed rest
// point. The model supplies the render-origin shift in both motion poses.
MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    let point = mul(float4(ctx.instance.xyz,1.),ctx.model).xyz;
    let wave = shader_vertex_0(ctx, point, 0.);
    v.position.z += wave.displacement.y + shader_vertex_1(ctx,0u).x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
