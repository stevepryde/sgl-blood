// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 cells; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    // First cell, row stride and span in cells. A zero span holds the
    // whole reference plane at one sampled height.
    let cell = uint2(v.uv * p.cells.z);
    v.position.y += shader_vertex_0(ctx, uint(p.cells.x) + cell.x + uint(p.cells.y) * cell.y).x;
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
