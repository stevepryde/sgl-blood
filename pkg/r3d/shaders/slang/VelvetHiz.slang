// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Dimensions.slang"

// WGSL port of Godot Engine's
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection_hiz.glsl
// (https://github.com/godotengine/godot, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable), MIT licensed
// (LICENSE-godot.txt). Modified: translated to WGSL; the odd-size shader
// variants are branches on the source size.

[[vk::binding(0, 0)]] Texture2D<float4> source;
[[vk::binding(1, 0)]] [format("r32f")] WTexture2D<float4> dest;

[shader("compute")]
[numthreads(8, 8, 1)]
void main(uint3 global_id : SV_DispatchThreadID) {
	let pixel_pos = int2(global_id.xy);
	let screen_size = int2(textureDimensions(dest));

	if (any(pixel_pos >= screen_size)) {
		return;
	}

	let parent_size = textureDimensions(source);
	let odd_width = (parent_size.x % 2u) != 0u;
	let odd_height = (parent_size.y % 2u) != 0u;

	var depth = source[pixel_pos * 2 + int2(0, 0)].x;
	depth = max(depth, source[pixel_pos * 2 + int2(1, 0)].x);
	depth = max(depth, source[pixel_pos * 2 + int2(0, 1)].x);
	depth = max(depth, source[pixel_pos * 2 + int2(1, 1)].x);

	if (odd_width) {
		depth = max(depth, source[pixel_pos * 2 + int2(2, 0)].x);
		depth = max(depth, source[pixel_pos * 2 + int2(2, 1)].x);
	}

	if (odd_height) {
		depth = max(depth, source[pixel_pos * 2 + int2(0, 2)].x);
		depth = max(depth, source[pixel_pos * 2 + int2(1, 2)].x);
	}

	if (odd_width && odd_height) {
		depth = max(depth, source[pixel_pos * 2 + int2(2, 2)].x);
	}

	dest.Store(pixel_pos, float4(depth, 0.0, 0.0, 0.0));
}
