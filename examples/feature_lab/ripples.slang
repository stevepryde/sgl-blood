// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 grid; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams params) {
    let cell = uint2(round(v.uv));
    let wave = shader_vertex_0(ctx, cell.y * uint(params.grid.x) + cell.x);
    v.position.y += wave.x;
    v.normal = normalize(float3(wave.y, 1.0, wave.z));
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams params) {
    return s;
}
