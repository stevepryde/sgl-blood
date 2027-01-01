// SPDX-License-Identifier: MIT OR Apache-2.0
#include <sgl/brdf.slang>
#include <sgl/stylized.slang>
#include <sgl/atmosphere_sample.slang>
#include <sgl/packing.slang>
#include <sgl/fullscreen.slang>

[shader("vertex")]
float4 scene_vs(uint id : SV_VertexID) : SV_Position {
    return fullscreen_position(fullscreen_corner(id));
}

[shader("fragment")]
float4 scene_fs(float4 p : SV_Position) : SV_Target {
    float3 color = float3(0.01);
    if (length(p.xy - float2(48,36)) < 12) color = float3(24,18,12);
    if (p.x > 128 && p.y > p.x * 0.5 - 22) color = sgl_diffuse_lambert(float3(8));
    return float4(color,1);
}
