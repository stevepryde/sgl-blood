// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 unused; };

// Samples of one 256 m tile, then its first row at increasing footprint.
// Green and blue expose compression and whitecaps on a separate close patch.
MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return v;
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    let ij = floor(ctx.pixel);
    let anchor = float3(4.*ij.x-128.,-128.,4.*min(ij.y,64.)-128.);
    let spacing = ij.y < 64. ? 6. : 8.+(ij.y-64.)*0.25;
    let wave = shader_input_0(anchor,spacing);
    let close = shader_input_0(float3(ctx.pixel.x*0.05,-4.,ctx.pixel.y*0.05),0.);
    s.emission = float3(2.+wave.displacement.y, close.folding, close.foam);
    return s;
}
