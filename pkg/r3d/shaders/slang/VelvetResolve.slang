// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "PrecisionF32.slang"
#include "VelvetToneMap.slang"
#include "VelvetCutoff.slang"

// WGSL port of Godot Engine's
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection_resolve.glsl
// (resolve_half) and of the SSR sampling in
// servers/rendering/renderer_rd/shaders/forward_clustered/scene_forward_clustered.glsl
// (resolve_full) (https://github.com/godotengine/godot, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable), MIT licensed
// (LICENSE-godot.txt). Modified: translated to WGSL; the normal-roughness
// buffers hold perceptual roughness directly, without Godot's dynamic-object
// encoding; the mip level is R32F; at full size, Godot's forward pass samples
// the mip chain where resolve_full writes it once for SGL3D's composition.
// Half-resolution UVs use the allocated texture dimensions, including odd sizes.
// Resolve neighborhoods use floor-based texel centers at the top/left borders,
// retaining interior weights, and clamp color and metadata together at all borders.
// The inverse tone map is godot_reflections_tone_map.wgsl's, which decodes the
// confidence with the radiance (D-120) and keeps a trace value that rounded
// to 1.0 in RGBA16F finite (#322). resolve_half writes nothing but 0 for a
// pixel the trace does not trace (the sky, roughness at or above
// ROUGHNESS_CUTOFF), whose reflection composition and the receivers take
// none of, before it reads its four samples; Godot's resolves every pixel.

// SGL3D's surface depth, which the half-size depth was taken from.
[[vk::binding(0, 0)]] DepthTexture2D source_depth;
[[vk::binding(1, 0)]] Texture2D<float4> source_normal_roughness;
[[vk::binding(2, 0)]] Texture2D<float4> source_depth_half;
[[vk::binding(3, 0)]] Texture2D<float4> source_normal_roughness_half;
[[vk::binding(4, 0)]] Texture2D<float4> source_color;
[[vk::binding(5, 0)]] Texture2D<float4> source_mip_level;
[[vk::binding(6, 0)]] [format("rgba16f")] WTexture2D<float4> output_color;
[[vk::binding(7, 0)]] SamplerState linear_sampler;

// Each 8x8 full-resolution workgroup reads only 6x6 = 36 unique half-resolution
// texels. Cooperatively cache them in workgroup memory and skip empty tiles.
static const uint HALF_TILE_DIM= 6u;
static const uint HALF_TILE_TEXELS= HALF_TILE_DIM * HALF_TILE_DIM;

groupshared Atomic<uint> tile_any_active;
groupshared uint tile_active_uniform;
groupshared float4 tile_color[HALF_TILE_TEXELS];
groupshared vector<lpfloat,4> tile_normal_rough[HALF_TILE_TEXELS];
groupshared float tile_depth[HALF_TILE_TEXELS];

void load_half_tile_texel(int2 half_origin, uint local_idx) {
	if (local_idx >= HALF_TILE_TEXELS) {
		return;
	}
	let half_size = int2(textureDimensions(source_color));
	let tx = int(local_idx % HALF_TILE_DIM);
	let ty = int(local_idx / HALF_TILE_DIM);
	let sample_pos = clamp(half_origin + int2(tx, ty), int2(0), half_size - 1);
	let sample_depth = source_depth_half[sample_pos].x;
	let sample_normal_roughness = source_normal_roughness_half[sample_pos];
	let sample_roughness = sample_normal_roughness.w;
	// Untraced blocks are absent support. A traced miss, in contrast,
	// must contribute its zero confidence to the weighted average.
	if (sample_depth == 0.0 || sample_roughness >= ROUGHNESS_CUTOFF) {
		tile_depth[local_idx] = -1.0;
		tile_color[local_idx] = float4(0.0);
		tile_normal_rough[local_idx] = vector<lpfloat,4>(0.0);
	} else {
		let sample_normal = normalize(sample_normal_roughness.xyz * 2.0 - 1.0);
		let uv = (float2(sample_pos) + 0.5) / float2(half_size);
		let mip_level = source_mip_level[sample_pos].x * 14.0;
		tile_depth[local_idx] = sample_depth;
		tile_normal_rough[local_idx] = vector<lpfloat,4>(float4(sample_normal, sample_roughness));
		// Invert the tone mapping we applied in the main trace pass.
		tile_color[local_idx] = ssr_inverse_tone_map(source_color.SampleLevel(linear_sampler, uv, mip_level));
	}
}

void eval_cached_sample(
	float depth,
	float3 normal,
	float roughness,
	uint idx,
	out float4 color,
	out float weight) {
	let sample_depth = tile_depth[idx];
	if (sample_depth < 0.0) {
		color = float4(0.0);
		weight = 0.0;
		return;
	}
	let nr = float4(tile_normal_rough[idx]);
	color = tile_color[idx];

	const float DEPTH_FACTOR = 2048.0;
	const float NORMAL_FACTOR = 32.0;
	const float ROUGHNESS_FACTOR = 16.0;

	let depth_diff = abs(depth - sample_depth);
	let weight_depth = exp(-depth_diff * DEPTH_FACTOR);

	let normal_diff = clamp(1.0 - dot(normal, nr.xyz), 0.0, 1.0);
	let weight_normal = exp(-normal_diff * NORMAL_FACTOR);

	let roughness_diff = abs(roughness - nr.w);
	let weight_roughness = exp(-roughness_diff * ROUGHNESS_FACTOR);

	weight = weight_depth * weight_normal * weight_roughness;
}

[shader("compute")]
[numthreads(8, 8, 1)]
void resolve_half(
	uint3 global_id : SV_DispatchThreadID,
	uint3 workgroup_id : SV_GroupID,
	uint local_idx : SV_GroupIndex) {
	let pixel_pos = int2(global_id.xy);
	let screen_size = int2(textureDimensions(output_color));
	let in_bounds = all(pixel_pos < screen_size);

	if (local_idx == 0u) {
		tile_any_active.store(0u);
	}
	GroupMemoryBarrierWithGroupSync();

	var depth = 0.0;
	var normal = float3(0.0);
	var roughness = ROUGHNESS_CUTOFF;
	var is_active = false;

	if (in_bounds) {
		depth = source_depth[pixel_pos];
		if (depth != 0.0) {
			let normal_roughness = source_normal_roughness[pixel_pos];
			roughness = normal_roughness.w;
			if (roughness < ROUGHNESS_CUTOFF) {
				normal = normalize(normal_roughness.xyz * 2.0 - 1.0);
				is_active = true;
			}
		}
		if (!is_active) {
			output_color.Store(pixel_pos, float4(0.0));
		}
	}

	if (is_active) {
		tile_any_active.store(1u);
	}
	GroupMemoryBarrierWithGroupSync();

	if (local_idx == 0u) {
		tile_active_uniform = tile_any_active.load();
	}
	GroupMemoryBarrierWithGroupSync();
	let sharedValue = tile_active_uniform;
	GroupMemoryBarrierWithGroupSync();
	if (sharedValue == 0u) {
		return;
	}

	// Cooperatively fetch and inverse-tone-map the 6x6 half-res support once per tile.
	let half_origin = int2(workgroup_id.xy) * 4 - 1;
	load_half_tile_texel(half_origin, local_idx);
	GroupMemoryBarrierWithGroupSync();

	if (!is_active) {
		return;
	}

	// Convert the full-resolution pixel center to half-resolution texel centers.
	let half_size = int2(textureDimensions(source_color));
	let half_tex_coord = (float2(pixel_pos) + 0.5) / float2(screen_size) * float2(half_size) - 0.5;
	let base_pixel = int2(floor(half_tex_coord));
	let bilinear_weights = frac(half_tex_coord);
	let base_local = uint2(base_pixel - half_origin);
	let row0 = base_local.y * HALF_TILE_DIM + base_local.x;
	let row1 = row0 + HALF_TILE_DIM;

	float4 color0 = {};
	float4 color1 = {};
	float4 color2 = {};
	float4 color3 = {};
	float weight0 = {};
	float weight1 = {};
	float weight2 = {};
	float weight3 = {};

	eval_cached_sample(depth, normal, roughness, row0, color0, weight0);
	eval_cached_sample(depth, normal, roughness, row0 + 1u, color1, weight1);
	eval_cached_sample(depth, normal, roughness, row1, color2, weight2);
	eval_cached_sample(depth, normal, roughness, row1 + 1u, color3, weight3);

	weight0 *= (1.0 - bilinear_weights.x) * (1.0 - bilinear_weights.y);
	weight1 *= bilinear_weights.x * (1.0 - bilinear_weights.y);
	weight2 *= (1.0 - bilinear_weights.x) * bilinear_weights.y;
	weight3 *= bilinear_weights.x * bilinear_weights.y;

	var result_color = color0 * weight0 + color1 * weight1 + color2 * weight2 + color3 * weight3;
	let result_weight = weight0 + weight1 + weight2 + weight3;
	if (result_weight > 0.0) {
		result_color /= result_weight;
	} else {
		result_color = float4(0.0);
	}

	output_color.Store(pixel_pos, result_color);
}

// scene_forward_clustered.glsl's "process ssr" at full size
// (SCREEN_SPACE_EFFECTS_FLAGS_RESOLVE_SSR): the mip chain at the pixel's mip
// level, with the trace pass's tone mapping inverted. Premultiplied alpha.
[shader("compute")]
[numthreads(8, 8, 1)]
void resolve_full(uint3 global_id : SV_DispatchThreadID) {
	let pixel_pos = int2(global_id.xy);
	let screen_size = float2(textureDimensions(output_color));

	if (any(float2(pixel_pos) >= screen_size)) {
		return;
	}

	let screen_uv = (float2(pixel_pos) + 0.5) / screen_size;
	var ssr_mip_level = source_mip_level[pixel_pos].x;
	ssr_mip_level *= 14.0;
	let ssr = ssr_inverse_tone_map(source_color.SampleLevel(linear_sampler, screen_uv, ssr_mip_level));

	output_color.Store(pixel_pos, ssr);
}
