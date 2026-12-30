// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    let path = scene_volume_path(ctx);
    s.emission = float3(path.length, path.bound != VOLUME_NONE ? 1.0 : 0.0, 0.0);
    return s;
}
