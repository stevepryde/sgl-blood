// SPDX-License-Identifier: MIT OR Apache-2.0
struct EffectParams { float4 value; };

float3 hdr_effect(float3 color, EffectContext ctx, EffectParams p) {
    let uv = ctx.uv;
    let mode = p.value.w;
    if (mode == 0.) return color * exp(-p.value.rgb * ctx.distance);
    if (mode == 1.) return ctx.view_depth >= SCENE_DEPTH_FAR ? float3(0.) : ctx.eye + ctx.ray * ctx.distance + p.value.xyz;
    if (mode == 2.) return float3(ctx.distance, ctx.view_depth, ctx.view_depth >= SCENE_DEPTH_FAR ? 1. : 0.);
    if (mode == 3.) return float3(ctx.exposure, ctx.time, ctx.phase * 3600.);
    if (mode == 4.) return float3(effect_color(uv).r, effect_view_depth(uv), effect_distance(uv));
    if (mode == 5.) return float3(ctx.pixel, ctx.size.x + ctx.size.y);
    if (mode == 6.) return ctx.pixel.y < p.value.x ? .5 + .5 * ctx.sun_dir : ctx.sun_color;
    let sampleUV = uv + p.value.xy;
    let n = effect_normal(sampleUV);
    if (mode == 7.) return any(n != 0.) ? .5 + .25 * n : float3(0.);
    return float3(float(effect_mask(sampleUV)), effect_view_depth(sampleUV), n.z + 1.);
}
