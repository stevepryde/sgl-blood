// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams {
    float width;
    float _pad0;
    float _pad1;
    float _pad2;
};

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.emission = shader_input_0(uint(max(ctx.uv.x, 0.0) * p.width)).rgb;
    return s;
}
