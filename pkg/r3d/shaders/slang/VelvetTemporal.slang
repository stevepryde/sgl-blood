// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/color_space.slang>
#include <sgl/packing.slang>
#include "TemporalReprojection.slang"
#include "VelvetCutoff.slang"
#include "VelvetToneMap.slang"

// Accumulates Godot's traced reflections over frames before its roughness
// filter. Godot's trace is deterministic, but TAA's jitter moves its depth,
// normal and radiance inputs every frame, so a thin bright hit appears at
// different pixels and the Gaussian mips spread each into a blob larger than
// TAA's neighbourhood. Wicked Engine's (revision
// 2ff1d9e7b36091d6edf9f823af77e6bc9af20e3b, MIT, see LICENSE-wicked.txt)
// shaders/ssr_temporalCS.hlsl, through temporal_reprojection.wgsl, as world
// rays accumulate. Modified: at Godot's traced size, on its tone-mapped
// premultiplied colour and confidence; no variance output; receiver depth is
// Godot's hi-z mip 0 and the pass keeps its own depth history; motion is at
// the traced size, from the pixel whose depth and normal-roughness the
// downsample kept at half resolution; pixels Godot does not trace (sky,
// roughness >= ROUGHNESS_CUTOFF) pass through. The result is written once,
// to the first level of the history half this frame writes: Godot's
// roughness filter builds its mip chain there and the resolve reads it, and
// the next frame accumulates over that level.
struct TemporalParams {
	// This frame's clip position to the previous frame's, neither with its
	// frame's jitter (TemporalView::reprojection).
	float4x4 reprojection;
	// Traced width, height, 1/width, 1/height.
	float4 size;
	// The previous reversed-Z infinite projection's near plane.
	float previous_near;
	// This frame's near plane.
	float near;
	// TEMPORAL_CONTINUES while history continues; clear, it resets.
	uint flags;
	uint padding;
	// Previous-minus-current raster jitter in +y-down UV space, for depth disocclusion.
	float2 jitter_delta;
	float2 padding_jitter;
};
static const uint TEMPORAL_CONTINUES= 1u;
[[vk::binding(0, 0)]] Texture2D<float4> temporal_current;
[[vk::binding(1, 0)]] Texture2D<float4> temporal_history;
[[vk::binding(2, 0)]] Texture2D<float4> reprojection;
[[vk::binding(3, 0)]] Texture2D<float4> motion;
[[vk::binding(4, 0)]] Texture2D<float4> depth;
[[vk::binding(5, 0)]] Texture2D<float4> temporal_depth_history;
[[vk::binding(6, 0)]] Texture2D<float4> normal_roughness;
[[vk::binding(7, 0)]] SamplerState linear_sampler;
[[vk::binding(8, 0)]] ConstantBuffer<TemporalParams> params;
[[vk::binding(9, 0)]] [format("rgba16f")] WTexture2D<float4> history_output;
[[vk::binding(10, 0)]] [format("r32f")] WTexture2D<float4> depth_output;

[shader("compute")]
[numthreads(8, 8, 1)]
void main(uint3 id : SV_DispatchThreadID) {
	let p = int2(id.xy);
	if (any(float2(id.xy) >= params.size.xy)) {
		return;
	}
	let z = depth[p].x;
	depth_output.Store(p, float4(z));
	let c = temporal_current[p];
	let traced = z > 0.0 && normal_roughness[p].w < ROUGHNESS_CUTOFF;
	if ((params.flags & TEMPORAL_CONTINUES) == 0u || !traced) {
		history_output.Store(p, c);
		return;
	}
	let view = TemporalView(params.reprojection, params.size, params.previous_near, params.near, params.jitter_delta);
	// SGL3D motion of the pixel whose depth `z` is.
	let moved = motion[p];
	var hit_z = reprojection[p].x;
	if (c.a <= 0.0) {
		// A miss within the clamp footprint can retain lit history. Move
		// that history with the closest reflected surface in the footprint.
		var best_hit_z = 0.0;
		for (var dy = -1; dy <= 1; dy++) {
			for (var dx = -1; dx <= 1; dx++) {
				if (dx == 0 && dy == 0) { continue; }
				let q = clamp(p + int2(dx, dy), int2(0), int2(params.size.xy) - 1);
				if (temporal_current[q].a > 0.0) {
					let nq = reprojection[q].x;
					let zq = depth[q].x;
					if (nq > 0.0 && abs(nq - zq) > 1e-5 * zq) {
						best_hit_z = max(best_hit_z, nq);
					}
				}
			}
		}
		if (best_hit_z > 0.0) { hit_z = best_hit_z; }
	}
	let previous = temporal_accumulate(view, p, c, moved, hit_z, z);
	var result = c;
	if (previous.disocclusion > DISOCCLUSION_THRESHOLD && temporal_saturated(previous.uv)) {
		let history = ssr_inverse_tone_map(max(previous.color, float4(0.0)));
		result = ssr_tone_map(lerp(ssr_inverse_tone_map(c), history, TEMPORAL_RESPONSE));
	}
	history_output.Store(p, max(result, float4(0.0)));
}
