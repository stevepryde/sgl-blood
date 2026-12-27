// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 cut; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    v.position.x += shader_vertex_1(ctx, 0u).x;
    v.position.y += shader_vertex_2(ctx, 0u).z;
    v.position.z += shader_vertex_0(ctx, uint2(2, 0)).x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    let row = shader_input_0(uint2(1, 0)).x;
    s.emission = float3(row, shader_input_1(0u).y, shader_input_2(0u).w);
    if (p.cut.x > 0.) s.base_color.a = step(ctx.uv.x, p.cut.x + row);
    return s;
}
