// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    let cell = uint2(clamp(v.uv, 0., 7.));
    let edge = min(v.uv, 8. - v.uv);
    let world = mul(float4(v.position, 1.), ctx.model).xyz;
    let sea = shader_vertex_1(ctx, world, .5);
    let wave = sgl_water_wave(shader_vertex_0(ctx, cell.x + 8u*cell.y),
        float4(sea.displacement.y, -sea.slope, 0.), min(edge.x, edge.y),
        shader_vertex_2(ctx, cell).x, .5);
    v.position.y += wave.x;
    v.normal = float3(wave.y, 1., wave.z);
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
