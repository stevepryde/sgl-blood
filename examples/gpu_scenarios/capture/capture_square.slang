// SPDX-License-Identifier: MIT OR Apache-2.0
struct EffectParams { float4 scale; };

float3 hdr_effect(float3 color, EffectContext context, EffectParams params) {
    return color * color * params.scale.rgb;
}
