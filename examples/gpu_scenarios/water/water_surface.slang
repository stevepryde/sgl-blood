// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

// One vertex per simulation cell. Preserve the measured slopes even on
// triangles too coarse for their face normal to represent the crest.
MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    let cell = uint2(round(v.uv * 63.));
    let wave = shader_vertex_0(ctx, cell.y * 64u + cell.x);
    v.position.y += wave.x;
    v.normal = normalize(float3(wave.y, 1., wave.z));
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
