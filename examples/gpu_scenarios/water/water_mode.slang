// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    let cell = uint2(ctx.pixel) % 8u;
    let h = 1024. * shader_input_0(cell.y*8u + cell.x).x;
    s.emission = float3(max(h,0.), max(-h,0.), 0.);
    return s;
}
