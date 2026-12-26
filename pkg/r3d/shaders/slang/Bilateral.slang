// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// DiligentFX relative-depth Gaussian on both tangent planes.
// Dot products are invariant under the view rotation.
static const float HALF_DEPTH_EXP2_SCALE= -1.4426950408889634 / (2.0 * 0.0075 * 0.0075);
float bilateral_weight(float spatial,float3 delta,float inv_z,float3 n,float3 ni) {
    let nd = max(0.0, dot(n, ni));
    if (nd <= 0.0) {
        return 0.0;
    }
    let plane_dist = max(abs(dot(n, delta)), abs(dot(ni, delta)));
    let rel = plane_dist * inv_z;
    let w_depth = exp2(rel * rel * HALF_DEPTH_EXP2_SCALE);
    let nd2 = nd * nd;
    return spatial * w_depth * (nd2 * nd2);
}
