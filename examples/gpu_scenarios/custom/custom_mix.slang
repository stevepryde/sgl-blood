// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams {
    float4 bias;
    float4x4 transform;
};

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    s.emission = p.bias.rgb + mul(p.transform, ctx.instance).rgb;
    return s;
}
