// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "VelvetCutoff.slang"

// WGSL port of Godot Engine's
// servers/rendering/renderer_rd/shaders/effects/screen_space_reflection_downsample.glsl
// (https://github.com/godotengine/godot, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable), MIT licensed
// (LICENSE-godot.txt). Modified: translated to WGSL; the odd-size shader
// variants are branches on the source size; the source depth is SGL3D's
// surface depth itself (infinite reversed-Z, the sky 0, as Godot's), with no
// copy of it between; the normal-roughness buffer is RGBA16F; SGL3D's motion (screen motion, depth motion and its validity) is
// copied from the same pixel as the depth and normal-roughness, for the
// temporal pass. Select a traceable pixel where possible (Crystal, DFX-58),
// independently of the conservative nearest depth the hierarchy needs.

[[vk::binding(0, 0)]] DepthTexture2D source_depth;
[[vk::binding(1, 0)]] Texture2D<float4> source_normal_roughness;
[[vk::binding(2, 0)]] [format("r32f")] WTexture2D<float4> dest_depth;
[[vk::binding(3, 0)]] [format("rgba16f")] WTexture2D<float4> dest_normal_roughness;
[[vk::binding(4, 0)]] Texture2D<float4> source_motion;
[[vk::binding(5, 0)]] [format("rgba16f")] WTexture2D<float4> dest_motion;

[[vk::binding(6, 0)]] [format("r32f")] WTexture2D<float4> dest_receiver_depth;

// Even dimensions use 2 samples, odd dimensions cover the overlapping
// third texel of Godot's downsample. A one-pixel axis has only one sample.
static const int MAX_EXTENT= 3;

bool same_plane_tap(int2 q, int2 size, float ref_depth, float3 ref_normal, out float z) {
	z = 0.0;
	if (any(q < int2(0)) || any(q >= size)) {
		return false;
	}
	z = source_depth[q];
	if (z <= 0.0 || abs(z - ref_depth) > 0.15 * ref_depth) {
		return false;
	}
	let nr = source_normal_roughness[q];
	return nr.w < ROUGHNESS_CUTOFF && dot(normalize(nr.xyz * 2.0 - 1.0), ref_normal) > 0.98;
}

float plane_axis_slope(int2 center, int2 step, int2 size, float ref_depth, float3 ref_normal) {
	var zm = 0.0;
	var zp = 0.0;
	let ok_m = same_plane_tap(center - step, size, ref_depth, ref_normal, zm);
	let ok_p = same_plane_tap(center + step, size, ref_depth, ref_normal, zp);
	if (ok_m && ok_p) {
		if (abs((zm + zp) - 2.0 * ref_depth) <= 0.02 * ref_depth) {
			return 0.5 * (zp - zm);
		}
		return select(abs(zm - ref_depth) <= abs(zp - ref_depth), ref_depth - zm, zp - ref_depth);
	}
	if (ok_m) {
		return ref_depth - zm;
	}
	if (ok_p) {
		return zp - ref_depth;
	}
	return 0.0;
}

[shader("compute")]
[numthreads(8, 8, 1)]
void main(uint3 global_id : SV_DispatchThreadID) {
	let pixel_pos = int2(global_id.xy);
	let dest_size = int2(textureDimensions(dest_depth));
	if (any(pixel_pos >= dest_size)) {
		return;
	}

	let size = int2(textureDimensions(source_depth));
	let extent = min(size, int2(2) + size % int2(2));
	var winner = pixel_pos * 2;
	var receiver_depth = 0.0;
	var normal_roughness = float4(0.0, 0.0, 0.0, 1.0);
	var blocker_depth = 0.0;
	var eligible = false;
	for (var y = 0; y < MAX_EXTENT; y++) {
		if (y >= extent.y) { break; }
		for (var x = 0; x < MAX_EXTENT; x++) {
			if (x >= extent.x) { break; }
			let p = pixel_pos * 2 + int2(x, y);
			let depth = source_depth[p];
			blocker_depth = max(blocker_depth, depth);
			if (depth == 0.0 || (eligible && depth <= receiver_depth)) { continue; }
			let surface = source_normal_roughness[p];
			let traceable = surface.w < ROUGHNESS_CUTOFF;
			if (traceable || (!eligible && depth > receiver_depth)) {
				winner = p;
				receiver_depth = depth;
				normal_roughness = surface;
				eligible = traceable;
			}
		}
	}
	// Device depth is affine in screen coordinates on a plane. Project the
	// selected receiver's tangent plane to the reduced texel's actual UV
	// using one- or two-sided coplanar differences so seam blocks stay on
	// their own plane without introducing a depth step against interior blocks.
	if (eligible) {
		let n = normalize(normal_roughness.xyz * 2.0 - 1.0);
		let gx = plane_axis_slope(winner, int2(1, 0), size, receiver_depth, n);
		let gy = plane_axis_slope(winner, int2(0, 1), size, receiver_depth, n);
		let center_px = (float2(pixel_pos) + 0.5) / float2(dest_size) * float2(size) - 0.5;
		let delta_px = clamp(center_px - float2(winner), float2(-2.0), float2(2.0));
		receiver_depth = max(receiver_depth + dot(float2(gx, gy), delta_px), 0.25 * receiver_depth);
	}
	dest_depth.Store(pixel_pos, float4(blocker_depth));
	dest_receiver_depth.Store(pixel_pos, float4(receiver_depth));
	dest_normal_roughness.Store(pixel_pos, normal_roughness);
	dest_motion.Store(pixel_pos, source_motion[winner]);
}
