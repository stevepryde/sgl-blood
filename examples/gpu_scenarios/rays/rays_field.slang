// SPDX-License-Identifier: MIT OR Apache-2.0
struct RayEmissionParams {
    float4 color;
    float4 stripe; // repeats, offset and width in periods, time to swap red and blue
};

float3 ray_emission(float2 uv, RayEmissionContext ctx, RayEmissionParams p) {
    float phase = frac(uv.x * p.stripe.x - p.stripe.y);
    float3 color = ctx.time < p.stripe.w ? p.color.rgb : p.color.bgr;
    return phase < p.stripe.z ? color : float3(0);
}
