// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "ReflectionReprojection.slang"
#include "VelvetCutoff.slang"
#include "VelvetToneMap.slang"

// WGSL port of Godot Engine's
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection.glsl
// (https://github.com/godotengine/godot, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable), MIT licensed
// (LICENSE-godot.txt). Modified: translated to WGSL for one view (no
// multiview); push constants are a uniform; the normal-roughness buffer holds
// perceptual roughness directly, without Godot's dynamic-object encoding; the
// mip level is stored in R32F; source_last_frame is this frame's radiance, so
// the host's reprojection is the identity. Godot's near-origin normal rejection
// is retained. Godot validates a ray that runs out of steps before confirming
// a hit at the finest level by its endpoint's depth proximity, which accepts
// unfinished endpoints beside a surface; here such a ray is a miss, as AR-12
// (specs/sgl3d-architecture.md) requires and Crystal does (sgl-post-fx
// PROVENANCE.md, DFX-38).
// Missing depth derivatives fall back to the receiver's stored normal, the
// normal source used by AMD SSSR (ffx-sssr/ffx_sssr.h, revision
// 34dcacd1feefcfab2855b82e76c7d711f2020a75). Exact zero-depth-gradient rays
// are rejected because this Godot/Supnik Z-parameterization cannot represent them.
// SGL3D also writes the post-projection depth of each receiver's reflected
// point, the input of godot_reflections_temporal.wgsl's hit reprojection.
// Radiance above binary16's range (+infinity) reads as its largest finite
// value, as FSR's PrepareRgb clamps its input, so the tone map makes no
// inf / inf (#464). The tone map encodes the confidence with the radiance
// (godot_reflections_tone_map.wgsl, D-120). A ray that crosses less than
// SCREEN_TRAVEL_MIN of the screen is a miss before the traversal divides by
// its travel, which Godot's does unguarded.

// The most steps a trace takes, the top of Godot's `ssr_max_steps` range
// (scene/resources/environment.cpp at the revision above), so a trace ends
// whatever its parameters say.
static const int MOST_STEPS= 512;

// The least a ray travels across the screen (in UV, per unit of device
// depth) to be traced. The traversal steps by a ray's depth, so a ray that
// keeps its screen position (a surface that faces the eye and reflects
// straight back along its own view ray: a mirror square to an orthographic
// view, or to the optical axis of a perspective one) has no screen edge to
// stop at: t_max and the first step are x / 0, and the hit position, ray
// length and mip level 0 * infinity. Device depth spans 1, so a ray under
// this travels under a millionth of the screen from end to end, within its
// own pixel at any render size, where the depth buffer holds nothing but
// its receiver.
static const float SCREEN_TRAVEL_MIN= 0.000001;

[[vk::binding(0, 0)]] Texture2D<float4> source_last_frame;
[[vk::binding(1, 0)]] Texture2D<float4> source_hiz;
[[vk::binding(2, 0)]] Texture2D<float4> source_normal_roughness;
[[vk::binding(3, 0)]] [format("rgba16f")] WTexture2D<float4> output_color;
[[vk::binding(4, 0)]] [format("r32f")] WTexture2D<float4> output_mip_level;
[[vk::binding(8, 0)]] [format("r32f")] WTexture2D<float4> output_reprojection;

// The half-resolution receiver may lie behind another sample in the
// same block. Ray traversal still sees the closest blocker in source_hiz.
[[vk::binding(9, 0)]] Texture2D<float4> receiver_depth;

struct SceneData {
	float4x4 projection;
	float4x4 inv_projection;
	float4x4 reprojection;
	float4 eye_offset;
};
[[vk::binding(5, 0)]] ConstantBuffer<SceneData> scene_data;

struct Params {
	int2 screen_size;
	int mipmaps;
	int num_steps;
	float distance_fade;
	float curve_fade_in;
	float depth_tolerance;
	uint orthogonal;
};
[[vk::binding(6, 0)]] ConstantBuffer<Params> params;
[[vk::binding(7, 0)]] SamplerState linear_sampler;

float2 compute_cell_count(int level) {
	let cell_count_x = max(1, params.screen_size.x >> uint(level));
	let cell_count_y = max(1, params.screen_size.y >> uint(level));
	return float2(float(cell_count_x), float(cell_count_y));
}

// SGL3D: the inverse projection's z and w rows alone, which Godot's whole
// product at x = y = 0 reduces to.
float linearize_depth(float depth) {
	let m = scene_data.inv_projection;
	return (m[2].z * depth + m[3].z) / (m[2].w * depth + m[3].w);
}

float3 compute_view_pos(float3 screen_pos) {
	float4 pos = {};
	pos = float4(screen_pos.xy * 2.0 - 1.0, screen_pos.z, 1.0);
	pos = mul(pos,scene_data.inv_projection);
	return pos.xyz / pos.w;
}

float3 compute_screen_pos(float3 pos) {
	var screen_pos = mul(float4(pos, 1.0),scene_data.projection);
	screen_pos = float4(screen_pos.xyz / screen_pos.w, screen_pos.w);
	return float3(screen_pos.xy * 0.5 + 0.5, screen_pos.z);
}

// SGL3D: a neighbour off the screen has no depth, 0 like sky. Godot relies on
// Vulkan's robust image access returning 0 for it; on Metal and Vulkan without
// robust access wgpu restricts an out-of-bounds load to the last texel, a
// negative coordinate too (compared as unsigned). That fakes a neighbour at
// the right or bottom edge's own depth, or at the opposite edge's depth.
float neighbour_depth(int2 pos) {
	if (any(pos < int2(0)) || any(pos >= params.screen_size)) {
		return 0.0;
	}
	return receiver_depth[pos].x;
}

// https://habr.com/ru/articles/744336/
float3 compute_geometric_normal(int2 pixel_pos, float depth_c, float3 view_c, float pixel_offset) {
	let H = float4(
			neighbour_depth(pixel_pos + int2(-1, 0)),
			neighbour_depth(pixel_pos + int2(-2, 0)),
			neighbour_depth(pixel_pos + int2(1, 0)),
			neighbour_depth(pixel_pos + int2(2, 0)));

	let V = float4(
			neighbour_depth(pixel_pos + int2(0, -1)),
			neighbour_depth(pixel_pos + int2(0, -2)),
			neighbour_depth(pixel_pos + int2(0, 1)),
			neighbour_depth(pixel_pos + int2(0, 2)));

	let he = abs((2.0 * H.xz - H.yw) - depth_c);
	let ve = abs((2.0 * V.xz - V.yw) - depth_c);

	// Sky has no finite view position with infinite reversed-Z. A derivative
	// needs a geometry sample on each axis; otherwise use the receiver normal
	// rather than reconstructing a surface from infinity.
	if ((H.x == 0.0 && H.z == 0.0) || (V.x == 0.0 && V.z == 0.0)) {
		return source_normal_roughness[pixel_pos].xyz * 2.0 - 1.0;
	}
	let h_sign = select(H.x != 0.0 && (H.z == 0.0 || he.x < he.y), -1, 1);
	let v_sign = select(V.x != 0.0 && (V.z == 0.0 || ve.x < ve.y), -1, 1);

	let screen_size = float2(params.screen_size);
	let view_h = compute_view_pos(float3((float2(pixel_pos) + float2(float(h_sign), 0.0) + pixel_offset) / screen_size, H[1 + h_sign]));
	let view_v = compute_view_pos(float3((float2(pixel_pos) + float2(0.0, float(v_sign)) + pixel_offset) / screen_size, V[1 + v_sign]));

	let h_der = float(h_sign) * (view_h - view_c);
	let v_der = float(v_sign) * (view_v - view_c);

	let geometric_normal = cross(v_der, h_der);
	if (dot(geometric_normal, geometric_normal) == 0.0) {
		return source_normal_roughness[pixel_pos].xyz * 2.0 - 1.0;
	}
	return geometric_normal;
}

static const float M_PI = 3.14159265359;

// SGL3D: the point `distance` beyond the receiver along its normalised view
// ray (AMD's reflection denoiser, reflection_reprojection.wgsl).
float reflected_depth(float3 receiver, float distance) {
	let clip = mul(float4(receiver, 1.0),scene_data.projection);
	return reflection_virtual_depth(clip.z / clip.w, length(receiver), distance);
}

bool is_near_origin_self_hit(int2 cell, float cell_depth, float hit_t, float2 screen_size, float3 screen_ray_dir, float3 ray_dir) {
	if (any(abs(screen_ray_dir.xy * hit_t) >= 2.0 / screen_size)) {
		return false;
	}
	if (any(cell < int2(0)) || any(cell >= params.screen_size)) {
		return false;
	}
	let cell_receiver = receiver_depth[cell].x;
	if (cell_receiver <= 0.0 || abs(cell_depth - cell_receiver) > 0.25 * cell_depth) {
		return false;
	}
	let hit_normal = source_normal_roughness[cell].xyz * 2.0 - 1.0;
	return dot(ray_dir, hit_normal) >= 0.0;
}

[shader("compute")]
[numthreads(8, 8, 1)]
void main(uint3 global_id : SV_DispatchThreadID) {
	let pixel_pos = int2(global_id.xy);

	if (any(pixel_pos >= params.screen_size)) {
		return;
	}

	let screen_size = float2(params.screen_size);
	var color = float4(0.0);
	var mip_level = 0.0;
	var reprojection = 0.0;

	float3 screen_pos = {};
	screen_pos = float3((float2(pixel_pos) + 0.5) / screen_size, receiver_depth[pixel_pos].x);

	let should_trace = screen_pos.z != 0.0;
	if (should_trace) {
		var pos = compute_view_pos(screen_pos);
		let receiver_pos = pos;

		let normal_roughness = source_normal_roughness[pixel_pos];
		let normal = normalize(normal_roughness.xyz * 2.0 - 1.0);
		// SGL3D: perceptual roughness as stored (Godot decodes its dynamic-object
		// flag and 127/255 scale here).
		let roughness = normal_roughness.w;

		// A broad lobe retains the filtered environment and probe light.
		if (roughness >= ROUGHNESS_CUTOFF) {
			output_color.Store(pixel_pos, float4(0.0));
			output_mip_level.Store(pixel_pos, float4(0.0));
			output_reprojection.Store(pixel_pos, float4(0.0));
			return;
		}

		let geom_normal = normalize(compute_geometric_normal(pixel_pos, screen_pos.z, pos, 0.5));

		// Add a small bias towards the geometry normal to prevent self intersections.
		pos += geom_normal * (1.0 - pow(clamp(dot(normal, geom_normal), 0.0, 1.0), 8.0));
		screen_pos = compute_screen_pos(pos);

		let view_dir = select(params.orthogonal != 0u, float3(0.0, 0.0, -1.0), normalize(pos + scene_data.eye_offset.xyz));
		var ray_dir = normalize(reflect(view_dir, normal));

		// Check if the ray is immediately intersecting with itself. If so, bounce!
		if (dot(ray_dir, geom_normal) < 0.0) {
			ray_dir = normalize(reflect(ray_dir, geom_normal));
		}

		var end_pos = pos + ray_dir;

		// Clip to near plane. Add a small bias so we don't go to infinity.
		if (end_pos.z > 0.0) {
			end_pos -= ray_dir / ray_dir.z * (end_pos.z + 0.00001);
		}

		let screen_end_pos = compute_screen_pos(end_pos);

		// Normalize Z to -1.0 or +1.0 and do parametric T tracing as suggested here:
		// https://hacksoflife.blogspot.com/2020/10/a-tip-for-hiz-ssr-parametric-t-tracing.html
		var screen_ray_dir = screen_end_pos - screen_pos;
		// No depth-plane parameter exists for a ray parallel to those planes.
		// Leave this ray to probe/sky fallback; do not perturb its direction.
		if (screen_ray_dir.z == 0.0) {
			output_color.Store(pixel_pos, float4(0.0));
			output_mip_level.Store(pixel_pos, float4(0.0));
			output_reprojection.Store(pixel_pos, float4(reflected_depth(receiver_pos, 0.0)));
			return;
		}
		screen_ray_dir /= abs(screen_ray_dir.z);
		// SGL3D: a ray that stays in its receiver's pixel meets only its
		// receiver, a miss with no length to blur over (SCREEN_TRAVEL_MIN).
		if (dot(screen_ray_dir.xy, screen_ray_dir.xy) < SCREEN_TRAVEL_MIN * SCREEN_TRAVEL_MIN) {
			output_color.Store(pixel_pos, float4(0.0));
			output_mip_level.Store(pixel_pos, float4(0.0));
			output_reprojection.Store(pixel_pos, float4(reflected_depth(receiver_pos, 0.0)));
			return;
		}

		let facing_camera = screen_ray_dir.z >= 0.0;

		// Find the screen edge point where we will stop tracing.
		let t0 = (float2(0.0) - screen_pos.xy) / screen_ray_dir.xy;
		let t1 = (float2(1.0) - screen_pos.xy) / screen_ray_dir.xy;
		let t2 = max(t0, t1);
		let t_max = min(t2.x, t2.y);

		let cell_step = float2(select(screen_ray_dir.x < 0.0, -1.0, 1.0), select(screen_ray_dir.y < 0.0, -1.0, 1.0));

		var cur_level = 0;
		var cur_iteration = min(params.num_steps, MOST_STEPS);
		// SGL3D: the hierarchy keeps every level, the roughness filter's
		// chain only those the mip level reaches (params.mipmaps).
		let hiz_levels = int(hizLevelCount());

		// Advance the start point to the closest next cell to prevent immediate self intersection.
		float t = {};
		{
			let cell_index = floor(screen_pos.xy * screen_size);
			let new_cell_index = cell_index + clamp(cell_step, float2(0.0), float2(1.0));
			let new_cell_pos = (new_cell_index / screen_size) + cell_step * 0.000001;
			let pos_t = (new_cell_pos - screen_pos.xy) / screen_ray_dir.xy;
			let edge_t = min(pos_t.x, pos_t.y);

			t = edge_t;
		}

		while ((cur_level >= 0 && cur_iteration > 0 && t < t_max)) {
			let cur_screen_pos = screen_pos + screen_ray_dir * t;

			let cell_count = compute_cell_count(cur_level);
			let cell_index = floor(cur_screen_pos.xy * cell_count);
			let cell_depth = source_hiz.Load(int3(int2(cell_index), cur_level)).x;
			let depth_t = (cell_depth - screen_pos.z) * screen_ray_dir.z; // Z is either -1.0 or 1.0 so we don't need to do a divide.

			let new_cell_index = cell_index + clamp(cell_step, float2(0.0), float2(1.0));
			let new_cell_pos = (new_cell_index / cell_count) + cell_step * 0.000001;
			let pos_t = (new_cell_pos - screen_pos.xy) / screen_ray_dir.xy;
			let edge_t = min(pos_t.x, pos_t.y);

			var hit = select(facing_camera, t <= depth_t, depth_t <= edge_t);
			var mip_offset = select(hit, -1, 1);

			if (cur_level == 0) {
				let z0 = linearize_depth(cell_depth);
				let z1 = linearize_depth(cur_screen_pos.z);
				let hit_t = select(facing_camera, t, max(t, depth_t));

				if ((z0 - z1) > params.depth_tolerance ||
					(hit && is_near_origin_self_hit(int2(cell_index), cell_depth, hit_t, screen_size, screen_ray_dir, ray_dir))) {
					hit = false;
					mip_offset = 0; // Keep the mip index the same to prevent it from decreasing and increasing in repeat.
				}
			}

			if (hit) {
				if (!facing_camera) {
					t = max(t, depth_t);
				}
			} else {
				t = edge_t;
			}

			cur_level = min(cur_level + mip_offset, hiz_levels - 1);
			cur_iteration -= 1;
		}

		let cur_screen_pos = screen_pos + screen_ray_dir * t;

		float4 reprojected_pos = {};
		reprojected_pos = float4(cur_screen_pos.xy * 2.0 - 1.0, cur_screen_pos.z, 1.0);
		reprojected_pos = mul(reprojected_pos,scene_data.reprojection);
		reprojected_pos = float4(reprojected_pos.xy / reprojected_pos.w * 0.5 + 0.5, reprojected_pos.zw);

		// Instead of hard rejecting samples, write sample validity to the alpha channel.
		// This allows invalid samples to write mip levels to let valid samples have smoother roughness transitions.
		var validity = 1.0;

		// Hit validation logic is referenced from here:
		// https://github.com/GPUOpen-Effects/FidelityFX-SSSR/blob/master/ffx-sssr/ffx_sssr.h

		let cur_pixel_pos = int2(cur_screen_pos.xy * screen_size);

		let hit_depth = source_hiz[cur_pixel_pos].x;
		// SGL3D: a hit is confirmed only by descending below the finest level;
		// a trace that ran out of steps first is a miss.
		if (cur_level >= 0 || t >= t_max || hit_depth == 0.0) {
			validity = 0.0;
		}

		// Preserve Godot's near-origin self-intersection test. Shading normals can
		// face along a grazing ray even when it hits visible target geometry.
		// Only test a hit against its own normal. A nearer rough blocker
		// can occupy the same block as a different glossy receiver.
		if (is_near_origin_self_hit(cur_pixel_pos, hit_depth, t, screen_size, screen_ray_dir, ray_dir)) {
			validity = 0.0;
		}

		let cur_pos = compute_view_pos(cur_screen_pos);
		let hit_pos = compute_view_pos(float3(cur_screen_pos.xy, hit_depth));

		let delta = length(cur_pos - hit_pos);
		let confidence = 1.0 - smoothstep(0.0, params.depth_tolerance, delta);
		validity *= clamp(confidence * confidence, 0.0, 1.0);

		var margin_blend = 1.0;
		let reprojected_pixel_pos = reprojected_pos.xy * screen_size;

		let margin = float2((screen_size.x + screen_size.y) * 0.05); // Make a uniform margin.
		{
			// Blend fading out towards inner margin.
			// 0.5 = midpoint of reflection
			let margin_grad = select(reprojected_pixel_pos < screen_size * 0.5, reprojected_pixel_pos, screen_size - reprojected_pixel_pos);
			margin_blend = smoothstep(0.0, margin.x * margin.y, margin_grad.x * margin_grad.y);
		}

		let ray_len = length(screen_ray_dir.xy * t);

		// Fade In / Fade Out
		let grad = ray_len;
		let fade_in = select(params.curve_fade_in == 0.0, 1.0, pow(clamp(grad, 0.0, 1.0), params.curve_fade_in));
		let fade_out = select(params.distance_fade == 0.0, 1.0, pow(clamp(1.0 - grad, 0.0, 1.0), params.distance_fade));
		var fade = fade_in * fade_out;

		// Ensure that precision errors do not introduce any fade. Even if it is just slightly below 1.0,
		// strong specular light can leak through the reflection.
		if (fade > 0.999) {
			fade = 1.0;
		}

		validity *= fade * margin_blend;

		// A miss reprojects with its receiver.
		reprojection = reflected_depth(receiver_pos, select(validity > 0.0, length(cur_pos - receiver_pos), 0.0));

		if (validity > 0.0) {
			color = float4(min(source_last_frame.SampleLevel(linear_sampler, reprojected_pos.xy, 0.0).xyz, float3(65504.0)), 1.0) * validity;

			// Tone map the SSR color to have smoother roughness filtering across samples with varying luminance.
			// SGL3D: the confidence with it.
			color = ssr_tone_map(color);
		}

		if (roughness > 0.001) {
			let cone_angle = min(roughness, 0.999) * M_PI * 0.5;
			let cone_len = ray_len;
			let op_len = 2.0 * tan(cone_angle) * cone_len; // Opposite side of iso triangle.
			float blur_radius = {};
			{
				// Fit to sphere inside cone (sphere ends at end of cone), something like this:
				// ___
				// \O/
				//  V
				//
				// as it avoids bleeding from beyond the reflection as much as possible. As a plus
				// it also makes the rough reflection more elongated.
				let a = op_len;
				let h = cone_len;
				let a2 = a * a;
				let fh2 = 4.0 * h * h;
				blur_radius = (a * (sqrt(a2 + fh2) - a)) / (4.0 * h);
			}

			// We approximate the integration in world space with a blur in screen space,
			// and use a mip bias, `log2(/* screen_space_blur_radius */ + 1.0)`, to approximate the screen space blur.
			// This + 1.0 is needed because mip level is logarithmic to the diameter (in pixels) of sampling region,
			// which is 1 pixel when no blur is applied (log2(1) = 0).
			mip_level = clamp(log2(blur_radius * max(screen_size.x, screen_size.y) / 16.0 + 1.0), 0.0, float(params.mipmaps - 1));
		}

		// Because we still write mip level for invalid pixels to allow for smooth roughness transitions,
		// this sometimes ends up creating a pyramid-like shape at very rough levels.
		// We can fade the mip level near the end to make it significantly less visible.
		mip_level *= pow(clamp(1.25 - ray_len, 0.0, 1.0), 0.2);
	}

	output_color.Store(pixel_pos, color);
	output_mip_level.Store(pixel_pos, float4(mip_level / 14.0, 0.0, 0.0, 0.0));
	output_reprojection.Store(pixel_pos, float4(reprojection, 0.0, 0.0, 0.0));
}

uint hizLevelCount() {
 uint w, h, levels;
 source_hiz.GetDimensions(0, w, h, levels);
 return levels;
}
