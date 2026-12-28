// SPDX-License-Identifier: MIT OR Apache-2.0
struct RayEmissionParams {
    float center;
    float red;
    float _pad0;
    float _pad1;
};

float3 ray_emission(float2 uv, RayEmissionContext ctx, RayEmissionParams p) {
    float distance = abs(uv.x - p.center);
    float power = 24.0 * max(1.0 - 12.0 * distance, 0.0);
    return float3(power * p.red, power * 0.05, power * (1.0 - p.red));
}
