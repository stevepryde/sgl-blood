// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/fullscreen.slang>
#include <sgl/color_space.slang>

// Spatial SSAA after three.js r187 (MIT), SSAARenderPass.js. Keep the
// equal-weight mean in f32. Identical samples have exactly zero residual,
// even at the largest half-float and the maximum shutter budget.
[[vk::binding(0, 0)]] Texture2D<float4> scene;
[[vk::binding(1, 0)]] Texture2D<float4> previous;

struct Sample {
    float4 position : SV_Position;
    nointerpolation uint index : TEXCOORD0;
};

// The host passes the sample index as first_instance. Match WebGPU
// instance_index on Metal too, including the base instance.
[shader("vertex")]
Sample sample_vertex(uint vertex : SV_VertexID, uint index : SV_VulkanInstanceID) {
    return Sample(fullscreen_position(fullscreen_corner(vertex)), index);
}

float3 update_mean(float3 prior, float3 current, uint count) {
    return prior + (current - prior) / float(count);
}

float3 mean(Sample input) {
    let pixel = int2(input.position.xy);
    let current = finite_scene_color(scene[pixel]).rgb;
    if (input.index == 0u) {
        return current;
    }
    return update_mean(previous[pixel].rgb, current, input.index + 1u);
}

[shader("fragment")]
float4 accumulate(Sample input) : SV_Target0 {
    return float4(mean(input), 1.);
}

[shader("fragment")]
float4 resolve(Sample input) : SV_Target0 {
    return finite_scene_color(float4(mean(input), 1.));
}
