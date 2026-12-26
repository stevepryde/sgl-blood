// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "VelvetToneMap.slang"

// WGSL port of Godot Engine's
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection_filter.glsl
// (https://github.com/godotengine/godot, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable), MIT licensed
// (LICENSE-godot.txt). Modified: translated to WGSL; push constants are a
// uniform; the destination is RGBA16F; a tap's weight takes the confidence
// its encoding holds (godot_reflections_tone_map.wgsl, D-120), where
// Godot's alpha is that confidence; tightened the workgroup tile to the exact
// 14x14 support (row-major LDS) and unrolled the 7-tap Gaussian with compile-time
// constant weights to avoid dynamic private-array indexing on Metal.

[[vk::binding(0, 0)]] Texture2D<float4> source;
[[vk::binding(1, 0)]] [format("rgba16f")] WTexture2D<float4> dest;

struct Params {
	int2 screen_size;
	uint mip_level;
	int pad;
};
[[vk::binding(2, 0)]] ConstantBuffer<Params> params;
[[vk::binding(3, 0)]] SamplerState source_sampler;

// 8x8 output tile + 3-texel radius on each side = 14x14 input support (196 texels)
// and 8x14 horizontal intermediate support (112 texels). Full FP32 storage preserves
// bilinearly interpolated HDR tone-map confidence (D-120); reusing `cache` in-place
// for the horizontal output keeps workgroup memory at 3,136 B (< 4 KB).
static const uint TILE_IN_DIM= 14u;
static const uint TILE_IN_TEXELS= TILE_IN_DIM * TILE_IN_DIM;
// Four passes of 64 invocations cover 196 <= 256 input texels (AR-12).
static const uint TILE_LOAD_PASSES= 4u;

groupshared float4 cache[TILE_IN_TEXELS];

// Godot's symmetric separable seven-tap Gaussian kernel.
static const float W0= 0.07130343198685299;
static const float W1= 0.1315141208431224;
static const float W2= 0.18987923288883812;
static const float W3= 0.21460642856237303;

float tap_weight(float4 c, float min_w) {
	return lerp(min_w, 1.0, ssr_confidence(c));
}

float4 apply_gaus_horz(uint lx, uint row, float min_w) {
	let base = row * TILE_IN_DIM + lx;
	let c0 = cache[base + 0u];
	let c1 = cache[base + 1u];
	let c2 = cache[base + 2u];
	let c3 = cache[base + 3u];
	let c4 = cache[base + 4u];
	let c5 = cache[base + 5u];
	let c6 = cache[base + 6u];

	let w0 = W0 * tap_weight(c0, min_w);
	let w1 = W1 * tap_weight(c1, min_w);
	let w2 = W2 * tap_weight(c2, min_w);
	let w3 = W3 * tap_weight(c3, min_w);
	let w4 = W2 * tap_weight(c4, min_w);
	let w5 = W1 * tap_weight(c5, min_w);
	let w6 = W0 * tap_weight(c6, min_w);

	let c = c0 * w0 + c1 * w1 + c2 * w2 + c3 * w3 + c4 * w4 + c5 * w5 + c6 * w6;
	let w = w0 + w1 + w2 + w3 + w4 + w5 + w6;
	return select(w > 0.0, c / w, float4(0.0));
}

float4 apply_gaus_vert(uint lx, uint ly, float min_w) {
	let base = ly * 8u + lx;
	let c0 = cache[base + 0u];
	let c1 = cache[base + 8u];
	let c2 = cache[base + 16u];
	let c3 = cache[base + 24u];
	let c4 = cache[base + 32u];
	let c5 = cache[base + 40u];
	let c6 = cache[base + 48u];

	let w0 = W0 * tap_weight(c0, min_w);
	let w1 = W1 * tap_weight(c1, min_w);
	let w2 = W2 * tap_weight(c2, min_w);
	let w3 = W3 * tap_weight(c3, min_w);
	let w4 = W2 * tap_weight(c4, min_w);
	let w5 = W1 * tap_weight(c5, min_w);
	let w6 = W0 * tap_weight(c6, min_w);

	let c = c0 * w0 + c1 * w1 + c2 * w2 + c3 * w3 + c4 * w4 + c5 * w5 + c6 * w6;
	let w = w0 + w1 + w2 + w3 + w4 + w5 + w6;
	return select(w > 0.0, c / w, float4(0.0));
}

float4 get_sample(int2 pixel_pos, float2 size) {
	return source.SampleLevel(source_sampler, (float2(pixel_pos) + 0.5) / size, 0.0);
}

[shader("compute")]
[numthreads(8, 8, 1)]
void main(
	uint3 global_id : SV_DispatchThreadID,
	uint3 local_id : SV_GroupThreadID,
	uint3 workgroup_id : SV_GroupID,
	uint local_idx : SV_GroupIndex) {
	let global = int2(global_id.xy);
	let origin = int2(workgroup_id.xy) * 8 - 3;
	let size = float2(params.screen_size);
	let min_w = clamp(float(params.mip_level) * 0.2, 0.0, 1.0);

	for (var pass_idx = 0u; pass_idx < TILE_LOAD_PASSES; pass_idx++) {
		let idx = local_idx + pass_idx * 64u;
		if (idx < TILE_IN_TEXELS) {
			let tx = int(idx % TILE_IN_DIM);
			let ty = int(idx / TILE_IN_DIM);
			cache[idx] = get_sample(origin + int2(tx, ty), size);
		}
	}

	GroupMemoryBarrierWithGroupSync();

	let lx = local_id.x;
	let ly = local_id.y;
	let h0 = apply_gaus_horz(lx, ly, min_w);
	var h1 = float4(0.0);
	if (ly < 6u) {
		h1 = apply_gaus_horz(lx, ly + 8u, min_w);
	}

	GroupMemoryBarrierWithGroupSync();

	cache[ly * 8u + lx] = h0;
	if (ly < 6u) {
		cache[(ly + 8u) * 8u + lx] = h1;
	}

	GroupMemoryBarrierWithGroupSync();

	if (any(global >= params.screen_size)) {
		return;
	}

	dest.Store(global, apply_gaus_vert(lx, ly, min_w));
}
