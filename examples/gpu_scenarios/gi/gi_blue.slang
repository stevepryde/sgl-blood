// SPDX-License-Identifier: MIT OR Apache-2.0
struct RayEmissionParams { float4 unused; };

float3 ray_emission(float2 uv, RayEmissionContext ctx, RayEmissionParams p) {
    return float3(0.0, 0.0, 6.0);
}
