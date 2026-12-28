// SPDX-License-Identifier: MIT OR Apache-2.0
struct ShaderParams { float4 tint; };

MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams params) {
    return v;
}

float mineral(float3 p) {
    let i = floor(p);
    let v = frac(p);
    let a = v * v * (3.0 - 2.0 * v);
    let x = dot(i, float3(1.0, 157.0, 11027.0)) + float4(0.0, 157.0, 11027.0, 11184.0);
    let h = frac(x * 0.1031);
    let k = frac((x + 1.0) * 0.1031);
    let b = h * (h + 33.33) * 3.0 + h;
    let c = k * (k + 33.33) * 3.0 + k;
    let s = lerp(frac(2.0 * b * b), frac(2.0 * c * c), a.x);
    return lerp(lerp(s.x, s.y, a.y), lerp(s.z, s.w, a.y), a.z);
}

MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams params) {
    var o = s;
    let p = ctx.position;
    let n = mineral(p * 1.7) * 0.47 + mineral(p * 6.9) * 0.32 + mineral(p * 21.0) * 0.16 + mineral(p * 75.0) * 0.05;
    let veins = abs(sin(p.y * 3.0 + p.x * 0.74 + p.z * 0.31 + n * 6.8));
    let seam = 1.0 - smoothstep(0.015, 0.055, abs(frac(p.y * 1.7 + 0.2) - 0.5));
    let wet = 1.0 - smoothstep(0.2, 1.45, p.y + 0.47 * n);
    let grain = (0.43 + 0.8 * n + 0.21 * exp(-veins * 15.0)) * (1.0 - 0.47 * seam);
    o.base_color = float4(s.base_color.rgb * grain * lerp(float3(1.0, 1.0, 1.0), float3(0.28, 0.54, 0.51), wet), 1.0);
    o.roughness = clamp(s.roughness + 0.22 * (n - 0.5) - wet * 0.21, 0.11, 0.85);
    if (p.y < -0.65 && s.normal.y > 0.99) {
        let tile = abs(frac(p.xz * 0.8) - 0.5);
        let grout = smoothstep(0.475, 0.498, max(tile.x, tile.y));
        let ring = 1.0 - smoothstep(0.012, 0.035, abs(abs(length(p.xz) - 5.75) - 0.1));
        o.base_color = float4(lerp(o.base_color.rgb * (1.0 - 0.72 * grout), float3(0.71, 0.39, 0.09), ring), 1.0);
    }
    return o;
}
