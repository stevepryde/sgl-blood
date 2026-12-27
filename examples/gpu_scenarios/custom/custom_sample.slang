// SPDX-License-Identifier: MIT OR Apache-2.0
struct EffectParams { float gain; };

float3 hdr_effect(float3 color, EffectContext ctx, EffectParams p) {
    uint3 coord = uint3(0, 0, ctx.uv.x < .5 ? 0 : 1);
    return p.gain * float3(shader_input_0(coord).x, shader_input_1(coord).y, shader_input_2(0u).x);
}
