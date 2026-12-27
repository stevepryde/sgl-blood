// SPDX-License-Identifier: MIT OR Apache-2.0
struct SkyLayerParams { float4 disc; };

float3 sky_layer(float3 base, SkyLayerContext ctx, SkyLayerParams p) {
    let gain = p.disc.x;
    if (p.disc.y == 0.) return float3(gain * step(.99, dot(ctx.ray_dir, ctx.sun_dir)));
    if (p.disc.y == 1.) {
        let moon = normalize(float3(.23, .16, 1.));
        return dot(ctx.ray_dir, moon) > .998 ? float3(gain, 1., 0.) : base;
    }
    if (p.disc.y == 2.) return float3(gain + step(.5, ctx.time) + ctx.ray_dir.x);
    let moving = normalize(float3(-.3125 + ctx.time * 4.6875, 0., -1.));
    return float3(gain * step(.998, dot(ctx.ray_dir, moving)));
}
