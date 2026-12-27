// SPDX-License-Identifier: MIT OR Apache-2.0
// SGL native continuous TAA, grounded in Bevy's crates/bevy_anti_alias/src/taa/taa.wesl
// (revision 92a29e701a6b0bf8846484c3999c2ba97d90dd06, MIT OR Apache-2.0, LICENSE-bevy.txt)
// for feedback endpoints and Salvi variance statistics, with Playdead's YCoCg conversion
// (revision 4795aa0007d464371abe60b7b28a1cf893a4e349, MIT, LICENSE-playdead.txt) and
// SGL's sequential component-wise 1.5-sigma YCoCg + linear RGB clamping.
// See crates/sgl-post-fx/PROVENANCE.md and specs/sgl3d-history/taa.md.
#include "FullScreenTriangleVS.slang"

static const float MAX_HALF_FLOAT = 65504.0;
static const float DEFAULT_HISTORY_BLEND_RATE = 0.1;
static const float MIN_HISTORY_BLEND_RATE = 0.015;
static const float MOVING_CONFIDENCE = 1.0 / DEFAULT_HISTORY_BLEND_RATE; // 10.0
static const float MAX_HISTORY_CONFIDENCE = 1.0 / MIN_HISTORY_BLEND_RATE; // 66.666664
static const float STILL_MOTION_PIXELS = 0.01;
static const float MOTION_UNJITTER_END_PIXELS = 0.10;
static const float VARIANCE_GAMMA = 1.5; // A 3:6 footprint puts its minority endpoint sqrt(2) deviations away.
static const float DEPTH_REL_TOLERANCE = 0.005;
static const float DEPTH_DISOCCLUSION_RAMP = 0.02;

static const uint FLAG_RESET = 1u;
static const uint FLAG_RIGID_MOTION = 2u;
static const uint FLAG_DEPTH_MOTION = 4u;
static const uint FLAG_REVERSED_DEPTH = 8u;
static const uint FLAG_BACKGROUND_CHANGED = 16u;
static const uint FLAG_CAMERA_MOVED = 32u;

struct Params
{
    float4 motion_and_jitter;      // xy: motion_to_pixels, zw: curr_jitter_px
    float4 jitter_delta_and_size;  // xy: prev_jitter_px - curr_jitter_px, zw: viewport_size
    float4 projection;             // [m[10], m[14], m[11], m[15]]
    float4 previous_projection;    // [m[10], m[14], m[11], m[15]]
    float4 previous_z;             // row 2 of curr_clip_to_prev_clip
    float4 previous_w;             // row 3 of curr_clip_to_prev_clip
    uint4 flags;                  // x: FLAG_* bitfield
};

[[vk::binding(0, 0)]] ConstantBuffer<Params> params;
[[vk::binding(1, 0)]] Texture2D<float4> scene;
[[vk::binding(2, 0)]] Texture2D<float4> motion;
#ifdef SGL_NATIVE_SPIRV
// Raw depth gathers use the scalar SRV. A depth-comparison image makes
// SPIRV-Cross emit GatherCmp, which would also require a comparison value.
[[vk::binding(3, 0)]] Texture2D<float> depth;
[[vk::binding(4, 0)]] Texture2D<float> previous_depth;
#else
[[vk::binding(3, 0)]] DepthTexture2D depth;
[[vk::binding(4, 0)]] DepthTexture2D previous_depth;
#endif
[[vk::binding(5, 0)]] Texture2D<float4> history;
[[vk::binding(6, 0)]] SamplerState point_sampler;
#if MASKS > 0
[[vk::binding(7, 0)]] Texture2D<float4> mask_a;
#endif
#if MASKS > 1
[[vk::binding(8, 0)]] Texture2D<float4> mask_b;
#endif

float max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float max4(float4 v) { return max(max(v.x, v.y), max(v.z, v.w)); }

// Bit-level finite sanitization (portable under WGSL finite-math assumptions):
// +Inf clamps to MAX_HALF_FLOAT (DFX-46); NaN, -Inf, and negative values clamp to 0.
float3 read_scene(int2 p) {
    // Positive IEEE 754 bit patterns sort in numeric order, then +Inf,
    // then NaNs. Negative values have the high bit set.
    let bits = asuint(scene.Load(int3(p, 0)).rgb);
    let finite = min(bits, uint3(asuint(MAX_HALF_FLOAT)));
    return select(bits > uint3(0x7f800000u), float3(0.0), asfloat(finite));
}

// Playdead MIT YCoCg transform (also credited by Bevy's taa.wesl).
float3 rgb_to_ycocg(float3 c) {
    let y = 0.25 * c.r + 0.5 * c.g + 0.25 * c.b;
    let co = 0.5 * c.r - 0.5 * c.b;
    let cg = -0.25 * c.r + 0.5 * c.g - 0.25 * c.b;
    return float3(y, co, cg);
}

float3 ycocg_to_rgb(float3 c) {
    return float3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z);
}

float view_depth(float z, float4 m) {
    let denom = m.z * z - m.x;
    if (abs(denom) < 1e-30) { return 1e30; }
    return (m.y - z * m.w) / denom;
}

struct DepthFootprint
{
    float near;
    float far;
    int2 closest;
    float slope_z;
};

// Device depth varies linearly across a plane. Only extend tolerance
// where a third sample corroborates the slope through the selected texel.
float plane_slope(float3 line, float near, float sky) {
    let m = params.projection;
    let residual = abs(line.x + line.z - 2.0 * line.y);
    let step = abs(line.z - line.x) * 0.5;
    if (any(line == float3(sky)) || residual > step * DEPTH_REL_TOLERANCE) { return 0.0; }
    return abs(view_depth(line.y, m) - view_depth(near, m));
}

// Four hardware gathers. Centre wins ties, then axes, then corners.
DepthFootprint gather_depth_3x3(int2 p, float2 size, int2 limit, bool reversed, float sky) {
    let uv = float2(p) / size;
    let tl = depth.Gather(point_sampler, uv);
    let tr = depth.Gather(point_sampler, uv, int2(1, 0));
    let bl = depth.Gather(point_sampler, uv, int2(0, 1));
    let br = depth.Gather(point_sampler, uv, int2(1, 1));
    let sign_z = (reversed ? 1.0 : -1.0);
    let z = tl.y * sign_z;
    let axis_raw = float4(tl.x, tr.y, tl.z, bl.y);    // L, R, U, D
    let axis = axis_raw * sign_z;
    let corners = float4(tl.w, tr.z, bl.x, br.y) * sign_z; // UL, UR, DL, DR
    let nearest = max(z, max4(max(axis, corners)));
    let farthest = min(z, -max4(max(-axis, -corners)));
    var offset = int2(1, 1);
    offset = (nearest == corners.z ? int2(-1, 1) : offset);
    offset = (nearest == corners.y ? int2(1, -1) : offset);
    offset = (nearest == corners.x ? int2(-1, -1) : offset);
    offset = (nearest == axis.w ? int2(0, 1) : offset);
    offset = (nearest == axis.z ? int2(0, -1) : offset);
    offset = (nearest == axis.y ? int2(1, 0) : offset);
    offset = (nearest == axis.x ? int2(-1, 0) : offset);
    offset = (nearest == z ? int2(0, 0) : offset);
    let near_raw = nearest * sign_z;
    let far_raw = farthest * sign_z;

    let row = (offset.y > 0 ? float3(bl.x, bl.y, br.y) : (offset.y < 0 ? float3(tl.w, tl.z, tr.z) : float3(tl.x, tl.y, tr.y)));
    let col = (offset.x > 0 ? float3(tr.z, tr.y, br.y) : (offset.x < 0 ? float3(tl.w, tl.x, bl.x) : float3(tl.z, tl.y, bl.y)));
    let slope_z = plane_slope(row, near_raw, sky) + plane_slope(col, near_raw, sky);
    return DepthFootprint(near_raw, far_raw, clamp(p + offset, int2(0), limit), slope_z);
}

float4 depth_gaps(float4 z, float sky, float expected) {
    let m = params.previous_projection;
    let denominator = m.z * z - m.x;
    let invalid = (z == float4(sky)) | (abs(denominator) < float4(1e-30));
    let view = (m.y - z * m.w) / select(invalid, float4(1.0), denominator);
    return select(invalid, float4(1e30), abs(view - expected));
}

// Validate the same surface used for velocity dilation (#791).
float compute_disocclusion(
    DepthFootprint f,
    float2 motion_px,
    float4 closest_motion,
    float2 size,
    int2 limit,
    float sky,
    float depth_weight) {
    let curr_all_sky = f.near == sky;
    let curr_has_sky = f.far == sky;

    // Consistent surface coordinates for both depth lookup and clip fallback.
    let base_px = float2(f.closest) + 0.5;
    let depth_prev_px = base_px - motion_px;
    let motion_speed_px = length(motion_px);
    let h = clamp(int2(floor(depth_prev_px + params.jitter_delta_and_size.xy)), int2(0), limit);

    var expected_prev_z = 0.0;
    if (!curr_all_sky) {
        let curr_z = view_depth(f.near, params.projection);
        if ((params.flags.x & FLAG_DEPTH_MOTION) != 0u && closest_motion.w > 0.0) {
            expected_prev_z = curr_z + closest_motion.z;
            if (expected_prev_z <= 0.0) { return 1.0; }
        } else {
            let ndc = float2(1.0, -1.0) * ((2.0 * base_px) / size - 1.0);
            let clip = float4(ndc, f.near, 1.0);
            let prev_w = dot(params.previous_w, clip);
            if (prev_w <= 0.0) { return 1.0; }
            let prev_ndc_z = dot(params.previous_z, clip) / prev_w;
            expected_prev_z = view_depth(prev_ndc_z, params.previous_projection);
            if (expected_prev_z <= 0.0) { return 1.0; }
        }
    }

    let slope_margin = f.slope_z * (1.0 - smoothstep(1.0, 2.0, motion_speed_px));
    let tol = expected_prev_z * DEPTH_REL_TOLERANCE + slope_margin;

    // Single-load interior fast path.
    let h0_raw = previous_depth.Load(int3(h, 0));
    let h0_is_sky = h0_raw == sky;
    if (curr_all_sky && h0_is_sky) {
        return 0.0;
    }
    if (!curr_all_sky && !h0_is_sky) {
        let h0_z = view_depth(h0_raw, params.previous_projection);
        if (abs(h0_z - expected_prev_z) <= tol) {
            return 0.0;
        }
    }

    // Full 3x3 previous_depth gather around h; check individual taps without bridging gaps.
    let huv = float2(h) / size;
    let g0 = previous_depth.Gather(point_sampler, huv);
    let g1 = previous_depth.Gather(point_sampler, huv, int2(1, 0));
    let g2 = previous_depth.Gather(point_sampler, huv, int2(0, 1));
    let g3 = previous_depth.Gather(point_sampler, huv, int2(1, 1));
    let axis = float4(g0.x, g0.z, g1.y, g2.y);
    let corners = float4(g0.w, g1.z, g2.x, g3.y);
    if (curr_all_sky) {
        return select(any(axis == float4(sky)) || any(corners == float4(sky)), 0.0, 1.0);
    }
    let gaps = min(depth_gaps(axis, sky, expected_prev_z), depth_gaps(corners, sky, expected_prev_z));
    let centre_gap = (h0_is_sky ? 1e30 : abs(view_depth(h0_raw, params.previous_projection) - expected_prev_z));
    let min_gap = min(centre_gap, -max4(-gaps));
    if (min_gap == 1e30) {
        return (curr_has_sky ? smoothstep(0.05, 1.0, motion_speed_px) : 1.0);
    }
    return depth_weight * smoothstep(0.0, expected_prev_z * DEPTH_DISOCCLUSION_RAMP, min_gap - tol);
}

float4 sample_history(float2 prev_pos_px, int2 limit, float motion_t) {
    let base = floor(prev_pos_px - 0.5);
    let t = prev_pos_px - (base + 0.5);
    let lo = max(int2(base), int2(0));
    let hi = min(int2(base) + 1, limit);
    let a = history.Load(int3(lo, 0));
    let b = history.Load(int3(int2(hi.x, lo.y), 0));
    let c = history.Load(int3(int2(lo.x, hi.y), 0));
    let d = history.Load(int3(hi, 0));
    // Ignore zero-weight taps for both confidence and mark propagation.
    let taps = select(bool4(true, t.x > 0.0, t.y > 0.0, all(t > float2(0.0))), float4(a.a, b.a, c.a, d.a), float4(MAX_HISTORY_CONFIDENCE));
    let nearest = (t.y >= 0.5 ? (t.x >= 0.5 ? d.a : c.a) : (t.x >= 0.5 ? b.a : a.a));
    let conf = lerp(abs(nearest), -max4(-abs(taps)), motion_t);
    let hdr = karis_bilinear(a.rgb, b.rgb, c.rgb, d.rgb, t);
    return float4(hdr, select(any(taps < float4(0.0)), -conf, conf));
}

// Four overlapping gathers cover the clamped 3x3. Repeats do not affect max.
float mask_max(Texture2D<float4> mask, float2 uv) {
    let tl = mask.GatherRed(point_sampler, uv);
    let tr = mask.GatherRed(point_sampler, uv, int2(1, 0));
    let bl = mask.GatherRed(point_sampler, uv, int2(0, 1));
    let br = mask.GatherRed(point_sampler, uv, int2(1, 1));
    return max4(max(max(tl, tr), max(bl, br)));
}

float sample_responsive_3x3(float2 uv) {
    var response = 0.0;
#if MASKS > 0
    response = mask_max(mask_a, uv);
#endif
#if MASKS > 1
    response = max(response, mask_max(mask_b, uv));
#endif
    return clamp(response, 0.0, 1.0);
}

// Normalized Karis weights suppress bright emitters without changing constant channels.
float3 karis_bilinear(float3 c00, float3 c10, float3 c01, float3 c11, float2 t) {
    let area = float4(1.0 - t.x, t.x, 1.0 - t.x, t.x)
             * float4(1.0 - t.y, 1.0 - t.y, t.y, t.y);
    let w = area / (float4(max3(c00), max3(c10), max3(c01), max3(c11)) + 1.0);
    let total = w.x + w.y + w.z + w.w;
    return (c00 * w.x + c10 * w.y + c01 * w.z + c11 * w.w) / max(total, 1e-30);
}

// The sign records coverage even on reset and off-screen writes. A fully
// responsive pixel needs a representable negative value distinct from -0.
float signed_confidence(float conf, float responsive) {
    return (responsive > 0.0 ? -max(conf * (1.0 - responsive), 1.0 / 1024.0) : conf);
}

[shader("fragment")]
float4 resolve(FullScreenTriangleVSOutput vertex) : SV_Target0 {
    let p = int2(vertex.f4PixelPos.xy);
    let size = params.jitter_delta_and_size.zw;
    let limit = int2(size) - 1;
    let center_hdr = read_scene(p);
    let responsive = sample_responsive_3x3(float2(p) / size);
    let fresh = float4(center_hdr, signed_confidence(1.0, responsive));

    if ((params.flags.x & FLAG_RESET) != 0u) {
        return fresh;
    }

    let reversed = (params.flags.x & FLAG_REVERSED_DEPTH) != 0u;
    let sky = (reversed ? 0.0 : 1.0);
    let f = gather_depth_3x3(p, size, limit, reversed, sky);

    // Pure-sky backdrop edit (M-10b): clears sky immediately without disturbing silhouettes.
    if ((params.flags.x & FLAG_BACKGROUND_CHANGED) != 0u && f.near == sky) {
        return fresh;
    }

    let closest_motion = motion.Load(int3(f.closest, 0));
    let motion_px = closest_motion.xy * params.motion_and_jitter.xy;
    let speed = max(abs(motion_px.x), abs(motion_px.y));
    let motion_t = smoothstep(STILL_MOTION_PIXELS, MOTION_UNJITTER_END_PIXELS, speed);
    let is_still = motion_t == 0.0;
    let prev_pos_px = (is_still ? float2(p) + 0.5 : (float2(p) + 0.5) - motion_px);

    // Strictly half-open [0, size) off-screen rejection before any integer conversion.
    if (any(prev_pos_px < float2(0.0)) || any(prev_pos_px >= size)) {
        return fresh;
    }

    // Integral displacement needs only one history texel.
    let fraction = prev_pos_px - floor(prev_pos_px) - 0.5;
    float4 sampled = {};
    if (all(fraction == float2(0.0))) {
        sampled = history.Load(int3(int2(prev_pos_px), 0));
    } else {
        sampled = sample_history(prev_pos_px, limit, motion_t);
    }
    let prev_hdr = sampled.rgb;
    let prev_conf = abs(sampled.a);

    // Interpolate the feedback rate itself. Interpolating its reciprocal
    // delays most of the response until the final part of the ramp.
    var conf_cap = 1.0 / lerp(MIN_HISTORY_BLEND_RATE, DEFAULT_HISTORY_BLEND_RATE, motion_t);
    if ((params.flags.x & FLAG_RIGID_MOTION) != 0u) {
        conf_cap = min(conf_cap, MOVING_CONFIDENCE);
    }
    let next_conf = min(prev_conf + 1.0, conf_cap);
    let overlap_area = (1.0 - abs(fraction.x)) * (1.0 - abs(fraction.y));
    let base_alpha = max(1.0 / next_conf, motion_t * (1.0 - overlap_area));

    // A departed mark clears immediately. Fade transport of a persistent
    // mark over the same interval as the current reconstruction.
    var rejection = (sampled.a < 0.0 ? motion_t : 0.0);
    if (responsive == 0.0 && sampled.a < 0.0 && motion_t < 1.0) {
        if (is_still || history.Load(int3(p, 0)).a < 0.0) { rejection = 1.0; }
    }
    let depth_change = (params.flags.x & FLAG_DEPTH_MOTION) != 0u
        && closest_motion.w > 0.0 && closest_motion.z != 0.0;
    var full_depth_test = depth_change || (params.flags.x & FLAG_CAMERA_MOVED) != 0u;
    var sky_switch = false;
    if (is_still && !full_depth_test && (f.near == sky || f.far != sky)) {
        let old = previous_depth.Load(int3(p, 0));
        sky_switch = (old == sky) != (f.near == sky);
        // A departed occluder can expose a still surface. Require every
        // current tap to be finite and behind the old centre so jittered
        // edges keep their history. The previous 3x3 confirms the gap.
        full_depth_test = f.far != sky && (reversed ? old > f.near : old < f.near);
    }
    if (full_depth_test || !is_still || sky_switch) {
        let disocclusion = compute_disocclusion(f, (is_still ? float2(0.0) : motion_px),
            closest_motion, size, limit, sky, (full_depth_test ? 1.0 : motion_t));
        rejection = max(rejection, disocclusion);
    }
    let alpha = lerp(base_alpha, 1.0, max(rejection, responsive));
    let confidence = lerp(next_conf, 1.0, rejection);
    let out_conf = signed_confidence(confidence, responsive);

    // Stationary rejected pixels output center_hdr directly without reading the 8 neighbors.
    if (alpha >= 1.0 && is_still) {
        return float4(center_hdr, out_conf);
    }

    // The nine scene loads also supply the current reconstruction.
    let lo = max(p - 1, int2(0));
    let hi = min(p + 1, limit);
    let c00 = read_scene(lo);
    let c10 = read_scene(int2(p.x, lo.y));
    let c20 = read_scene(int2(hi.x, lo.y));
    let c01 = read_scene(int2(lo.x, p.y));
    let c11 = center_hdr;
    let c21 = read_scene(int2(hi.x, p.y));
    let c02 = read_scene(int2(lo.x, hi.y));
    let c12 = read_scene(int2(p.x, hi.y));
    let c22 = read_scene(hi);
    let hdr_min = min(c11, min(min(min(c00, c10), min(c20, c01)), min(min(c21, c02), min(c12, c22))));
    let hdr_max = max(c11, max(max(max(c00, c10), max(c20, c01)), max(max(c21, c02), max(c12, c22))));

    // Current-frame Karis-weighted bilinear unjittering during motion (0 at rest).
    var current_hdr = center_hdr;
    if (motion_t > 0.0) {
        let jitter_px = params.motion_and_jitter.zw;
        let right = jitter_px.x > 0.0;
        let down = jitter_px.y > 0.0;
        let corner = (down ? (right ? c22 : c02) : (right ? c20 : c00));
        let unj = karis_bilinear(c11, (right ? c21 : c01), (down ? c12 : c10),
                                   corner, min(abs(jitter_px), float2(1.0)));
        let w0 = (1.0 - motion_t) / (1.0 + max3(center_hdr));
        let w1 = motion_t / (1.0 + max3(unj));
        current_hdr = clamp((center_hdr * w0 + unj * w1) / max(w0 + w1, 1e-30), hdr_min, hdr_max);
    }

    if (alpha >= 1.0) {
        return float4(current_hdr, out_conf);
    }

    // SGL adaptation: sequential component-wise Salvi 1.5-sigma YCoCg clamp in
    // linear HDR about c11, followed by observed linear RGB bounds clamp (each
    // fixed-box clamp is 1-Lipschitz, avoiding zero-width binary16 flashes, and
    // keeping constant RGB channels exact; Karis weights handle HDR fireflies).
    let y00 = rgb_to_ycocg(c00 - c11);
    let y10 = rgb_to_ycocg(c10 - c11);
    let y20 = rgb_to_ycocg(c20 - c11);
    let y01 = rgb_to_ycocg(c01 - c11);
    let y21 = rgb_to_ycocg(c21 - c11);
    let y02 = rgb_to_ycocg(c02 - c11);
    let y12 = rgb_to_ycocg(c12 - c11);
    let y22 = rgb_to_ycocg(c22 - c11);
    let m1 = y00 + y10 + y20 + y01 + y21 + y02 + y12 + y22;
    let m2 = y00 * y00 + y10 * y10 + y20 * y20 + y01 * y01 + y21 * y21 + y02 * y02 + y12 * y12 + y22 * y22;
    let mean = m1 * (1.0 / 9.0);
    let std_dev = sqrt(max(m2 * (1.0 / 9.0) - mean * mean, float3(0.0)));
    let ycocg_min = min(float3(0.0), min(min(min(y00, y10), min(y20, y01)), min(min(y21, y02), min(y12, y22))));
    let ycocg_max = max(float3(0.0), max(max(max(y00, y10), max(y20, y01)), max(max(y21, y02), max(y12, y22))));
    let aabb_min = clamp(mean - VARIANCE_GAMMA * std_dev, ycocg_min, float3(0.0));
    let aabb_max = clamp(mean + VARIANCE_GAMMA * std_dev, float3(0.0), ycocg_max);
    let clamped_ycocg = clamp(rgb_to_ycocg(prev_hdr - c11), aabb_min, aabb_max);
    let history_hdr = clamp(c11 + ycocg_to_rgb(clamped_ycocg), hdr_min, hdr_max);
    let resolved = karis_blend(history_hdr, current_hdr, alpha);
    return store_color(clamp(resolved, hdr_min, hdr_max), out_conf);
}

float3 karis_blend(float3 a, float3 b, float t) {
    let wa = (1.0 - t) / (1.0 + max3(a));
    let wb = t / (1.0 + max3(b));
    // The difference form preserves constant channels up to the HDR ceiling.
    return a + (b - a) * (wb / (wa + wb));
}

// Round to nearest before Metal's attachment conversion (see PROVENANCE).
float4 store_color(float3 colorOut, float out_conf) {
#ifdef SGL_NATIVE_SPIRV
    return float4(RoundToBinary16Pair(colorOut.xy), RoundToBinary16Pair(float2(colorOut.z, out_conf)));
#else
    return f16tof32(f32tof16(float4(colorOut, out_conf)));
#endif
}
