// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>
// Shared packed working-visibility word layout and bilateral spatial denoise
// kernel owned by ambient occlusion (one owner shared by `ambient_occlusion.wgsl`
// and `temporal.wgsl`).
//
// Word layout (R32Uint):
// - bits 0..7:  XeGTAO R8 working visibility (0..1.5 mapped to 0..255)
// - bits 8..15: XeGTAO R8 packed edges (left, right, top, bottom; 2 bits each),
//               or in half-resolution Low mode, bits 8..9 hold the 2x2 block
//               representative offset (`dx | (dy << 1)`).
// - bit 16:     sky flag (SGL3D's own; keeps sky and surfaces from blending)
// - bit 17:     checkerboard-unset flag (reconstructed bilaterally from
//               evaluated cardinal neighbors)
static const uint WORKING_EDGES_SHIFT= 8u;
static const uint WORKING_SKY= 1u << 16u;
static const uint WORKING_UNSET= 1u << 17u;
static const uint WORKING_INVALID= WORKING_SKY | WORKING_UNSET;

// XeGTAO_OutputWorkingTerm's 8-bit visibility over 0 to 1.5, its working scale.
uint working_visibility(float visibility) {
    return uint(clamp(visibility / 1.5, 0.0, 1.0) * 255.0 + 0.5);
}
uint pack_working(uint visibility, uint packed_edges) {
    return visibility | (packed_edges << WORKING_EDGES_SHIFT);
}
uint pack_half_working(uint visibility, uint rep_offset) {
    return visibility | ((rep_offset & 3u) << WORKING_EDGES_SHIFT);
}
uint2 unpack_half_offset(uint word) {
    let bits = (word >> WORKING_EDGES_SHIFT) & 3u;
    return uint2(bits & 1u, (bits >> 1u) & 1u);
}
uint half_visibility_q8(float weighted_work_vis) {
    return min(255u, uint(weighted_work_vis * 1.5 * 255.0 + 0.5));
}
// Packed checkerboard pair word stored at `(x >> 1, y)` in `working`:
// - bits 0..7:   active pixel R8 working visibility (0..255)
// - bits 8..15:  active pixel R8 packed edges
// - bits 16..23: skipped pixel R8 packed edges
// - bit 24:      parity (0 = left pixel active, 1 = right pixel active)
// - bit 25:      active pixel sky flag
// - bit 26:      skipped pixel sky flag
// Halves `main_pass` writes and `resolve_from_working` global `working` reads.
uint pack_checker_pair(uint active_word, uint skip_word, uint parity) {
    let active_sky = (active_word >> 16u) & 1u;
    let skip_sky = (skip_word >> 16u) & 1u;
    let skip_edges = (skip_word >> WORKING_EDGES_SHIFT) & 255u;
    return (active_word & 0xffffu)
        | (skip_edges << 16u)
        | (parity << 24u)
        | (active_sky << 25u)
        | (skip_sky << 26u);
}
uint unpack_checker_side(uint pair, uint side) {
    let is_active = side == ((pair >> 24u) & 1u);
    if (is_active) {
        let sky = (pair >> 25u) & 1u;
        return (pair & 0xffffu) | (sky << 16u);
    }
    let skip_sky = (pair >> 26u) & 1u;
    let skip_edges = (pair >> 16u) & 255u;
    return select(skip_sky != 0u, working_visibility(1.0) | WORKING_SKY, (skip_edges << WORKING_EDGES_SHIFT) | WORKING_UNSET);
}
// The working bent normal (R32Uint beside the working word): a world-space
// unit vector in XeGTAO_EncodeVisibilityBentNormal's 8 bits an axis (signed
// here, so 0 is the zero vector, which marks none: sky, skipped, degenerate).
uint pack_bent(float3 bent) {
    return pack4x8snorm(float4(bent, 0.0));
}
float3 unpack_bent(uint word) {
    return unpack4x8snorm(word).xyz;
}
// `v` normalized, or 0 where it has no direction (XeGTAO_Output's normalize,
// guarded: a sum of no bent normals stays none).
float3 unit_or_zero(float3 v) {
    let length_sq = dot(v, v);
    return select(length_sq > 1e-12, v * rsqrt(max(length_sq, 1e-12)), float3(0.0));
}
float4 unpack_edges(uint word) {
    return xegtao_unpack_edges((word >> WORKING_EDGES_SHIFT) & 255u);
}
float4 unpack_visibility(uint4 words) {
    return float4(words & uint4(255u)) / 255.0;
}
float4 valid_weights(uint4 words) {
    return float4((words & uint4(WORKING_INVALID)) == uint4(0u));
}

XeGtaoDenoiseWeights evaluated_weights(uint center, uint4 cardinal, uint4 corners) {
    let weights = xegtao_denoise_weights(unpack_edges(center),
        unpack_edges(cardinal.x), unpack_edges(cardinal.y),
        unpack_edges(cardinal.z), unpack_edges(cardinal.w));
    return XeGtaoDenoiseWeights(weights.cardinal * valid_weights(cardinal), weights.corners * valid_weights(corners));
}

uint evaluated_visibility(uint center, uint4 cardinal, uint4 corners, XeGtaoDenoiseWeights weights) {
    let sum = float(center & 255u) / 255.0 * 1.2 + dot(weights.cardinal, unpack_visibility(cardinal))
        + dot(weights.corners, unpack_visibility(corners));
    let weight = 1.2 + dot(weights.cardinal, float4(1.0)) + dot(weights.corners, float4(1.0));
    return min(255u, uint((sum / weight) * 1.5 * 255.0 + 0.5));
}

// Prefer mutual edges. A one-sided connection still needs the receiver's
// approval. A missing sample with no connected surface contributes no AO.
float4 skipped_weights(uint center, uint4 cardinal) {
    let connected = unpack_edges(center) * valid_weights(cardinal);
    let reverse = float4((cardinal >> uint4(12u, 14u, 8u, 10u)) & uint4(3u)) / 3.0;
    let mutual = connected * reverse;
    return select(any(mutual > float4(0.0)), mutual, connected);
}
uint skipped_visibility(uint4 cardinal, float4 weights) {
    let weight = dot(weights, float4(1.0));
    if (weight == 0.0) { return 255u; }
    let visibility = dot(weights, unpack_visibility(cardinal)) / weight;
    return min(255u, uint(visibility * 1.5 * 255.0 + 0.5));
}
