// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    if (ctx.instance.w == 0.) {
        let point = mul(float4(v.position,1.),ctx.model).xyz;
        let wave = shader_vertex_0(ctx,point,0.);
        v.position += wave.displacement;
    } else {
        // A vertical caster moves sideways to expose the shadow edge.
        let wave = shader_vertex_0(ctx,ctx.instance.xyz,0.);
        v.position.x += clamp(wave.displacement.y,-0.5,0.5);
    }
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    return s;
}
