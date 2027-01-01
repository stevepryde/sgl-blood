// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>

__target_intrinsic(wgsl, "pack2x16float")
uint packHalf2(float2 v) {
#ifdef SGL_NATIVE_SPIRV
    // These operations work on float32 and uint32, even on adapters without
    // native 16-bit arithmetic. Slang lowers f32tof16 to 16-bit types.
    return spirv_asm { result:$$uint = OpExtInst glsl450 PackHalf2x16 $v; };
#else
    uint2 h = f32tof16(v);
    return h.x | (h.y << 16u);
#endif
}
__target_intrinsic(wgsl, "unpack2x16float")
float2 unpackHalf2(uint bits) {
#ifdef SGL_NATIVE_SPIRV
    return spirv_asm { result:$$float2 = OpExtInst glsl450 UnpackHalf2x16 $bits; };
#else
    return f16tof32(uint2(bits & 65535u, bits >> 16u));
#endif
}
__target_intrinsic(wgsl, "pack4x8snorm")
uint pack4x8snorm(float4 value) {
    uint4 b = uint4(int4(floor(0.5 + 127.0 * clamp(value,-1.0,1.0)))) & 255u;
    return b.x | (b.y << 8u) | (b.z << 16u) | (b.w << 24u);
}
__target_intrinsic(wgsl, "unpack4x8snorm")
float4 unpack4x8snorm(uint word) {
    int4 b = int4(uint4(word) << uint4(24,16,8,0)) >> 24;
    return max(float4(b) / 127.0, -1.0);
}

// Interleaved gradient noise (Jimenez 2014, "Next Generation Post Processing
// in Call of Duty: Advanced Warfare"), varied per frame.
//
// Ports Bevy 9d12036 crates/bevy_pbr/src/render/utils.wesl
// interleaved_gradient_noise, MIT OR Apache-2.0 (../../LICENSE-bevy.txt).
float sgl_interleaved_gradient_noise(float2 pixel_coordinates,uint frame) {
 let xy=pixel_coordinates+5.588238*float(frame%64u);
 return frac(52.9829189*frac(0.06711056*xy.x+0.00583715*xy.y));
}

float interleaved_gradient_noise(float2 xy,uint frame) { return sgl_interleaved_gradient_noise(xy,frame); }
float4 sgl_sample_blue_noise(Texture2D<float4> blue_noise_tex, uint2 pixel_xy, uint frame, uint2 golden_offset = uint2(39u,23u)) {
    return blue_noise_tex[(pixel_xy + frame * golden_offset) % textureDimensions(blue_noise_tex)];
}
// Right-handed Y-up world, -Z camera forward, top-left UV, reversed depth.
static const float SGL_SCENE_DEPTH_FAR = 1e30;
#ifndef SGL_MATRIX_ROW_MAJOR
#define SGL_MATRIX_ROW_MAJOR 0
#endif
// Multiply a CPU-uploaded math.Mat4 `m` by column vector `v`, invariant across
// -matrix-layout-column-major (default) and -matrix-layout-row-major (-DSGL_MATRIX_ROW_MAJOR=1).
float4 sgl_mul_mat4(float4x4 m, float4 v) {
#if defined(SGL_MATRIX_ROW_MAJOR) && SGL_MATRIX_ROW_MAJOR
    return mul(v, m);
#else
    return mul(m, v);
#endif
}
// Access mathematical element (row, col) of a CPU-uploaded math.Mat4 `m`
// (where CPU column `col` row `row` sits at byte 16*col + 4*row).
float sgl_mat4_elem(float4x4 m, uint row, uint col) {
#if defined(SGL_MATRIX_ROW_MAJOR) && SGL_MATRIX_ROW_MAJOR
    return m[col][row];
#else
    return m[row][col];
#endif
}
// Extract mathematical row `row` of a CPU-uploaded math.Mat4 `m`.
float4 sgl_mat4_row(float4x4 m, uint row) {
#if defined(SGL_MATRIX_ROW_MAJOR) && SGL_MATRIX_ROW_MAJOR
    return float4(m[0][row], m[1][row], m[2][row], m[3][row]);
#else
    return m[row];
#endif
}
float sgl_linearize_depth_infinite_rev_z(float near_plane, float device_z) {
    return near_plane / max(device_z, 1e-30);
}
float linear_depth(float near, float z) { return sgl_linearize_depth_infinite_rev_z(near, z); }
float sgl_linearize_depth_proj(float4x4 proj, float device_z) {
    let p22 = sgl_mat4_elem(proj, 2u, 2u);
    let p23 = sgl_mat4_elem(proj, 2u, 3u);
    let p32 = sgl_mat4_elem(proj, 3u, 2u);
    let p33 = sgl_mat4_elem(proj, 3u, 3u);
    let denom = device_z * p32 - p22;
    if (device_z <= 0.0 || abs(denom) <= 1e-30) {
        return SGL_SCENE_DEPTH_FAR;
    }
    return clamp(-(p23 - device_z * p33) / denom, 0.0, SGL_SCENE_DEPTH_FAR);
}
float2 sgl_uv_to_ndc(float2 uv) { return float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0); }
float2 sgl_ndc_to_uv(float2 ndc) { return float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5); }

float3 sgl_reconstruct_world_pos(float2 uv, float device_z, float4x4 inv_view_proj) {
    let clip = float4(sgl_uv_to_ndc(uv), device_z, 1.0);
    let world_h = sgl_mul_mat4(inv_view_proj, clip);
    let inv_w = select(abs(world_h.w) > 1e-30, 1.0 / world_h.w, 0.0);
    return world_h.xyz * inv_w;
}
float2 sgl_octahedral_encode(float3 v) {
    let l1 = max(abs(v.x) + abs(v.y) + abs(v.z), 1e-30);
    let n = v / l1;
    let wrap = (1.0 - abs(n.yx)) * select(n.xy > float2(0.0), float2(1.0), float2(-1.0));
    return select(n.z >= 0.0, n.xy, wrap);
}
float3 sgl_octahedral_decode(float2 v) {
    var n = float3(v, 1.0 - abs(v.x) - abs(v.y));
    let t = clamp(-n.z, 0.0, 1.0);
    n = float3(n.xy + select(n.xy >= float2(0.0), float2(-t), float2(t)), n.z);
    return normalize(n);
}
float2 octahedral_encode(float3 v) { return sgl_octahedral_encode(v); }
float3 octahedral_decode(float2 v) { return sgl_octahedral_decode(v); }
static const float SGL_MOTION_UV_LIMIT = 2.0;
float2 sgl_encode_motion_clip(float4 current_clip, float4 previous_clip) {
    let scale = float2(0.5, -0.5);
    let current_w = max(current_clip.w, 1e-30);
    let current_xy = current_clip.xy * scale;
    let current = current_xy / current_w;
    // The motion times the previous w, finite as w reaches zero; at or behind
    // the plane only the previous position's direction remains.
    let previous_w = max(previous_clip.w, 0.0);
    let previous_xy = previous_clip.xy * scale;
    let scaled = current * previous_w - previous_xy;
    let longest = max(abs(scaled.x), abs(scaled.y));
    if (previous_w > 0.0 && longest <= SGL_MOTION_UV_LIMIT * previous_w) {
        let safe_previous_w = max(previous_clip.w, 1e-30);
        let previous = previous_xy / safe_previous_w;
        let anchor = select(safe_previous_w >= current_w, current, previous);
        let delta = (current_xy - previous_xy) + anchor * (safe_previous_w - current_w);
        return delta / max(current_w, safe_previous_w);
    }
    // Directly behind the previous camera no direction remains.
    if (longest <= 0.0) {
        return float2(SGL_MOTION_UV_LIMIT, 0.0);
    }
    return scaled / longest * SGL_MOTION_UV_LIMIT;
}


float2 sgl_compute_velocity_uv(float3 current_world, float3 prev_world, float4x4 current_unjittered_vp, float4x4 prev_unjittered_vp) {
    return sgl_encode_motion_clip(sgl_mul_mat4(current_unjittered_vp,float4(current_world,1.0)),
                                sgl_mul_mat4(prev_unjittered_vp,float4(prev_world,1.0)));
}
float3 sgl_triplanar_weights(float3 world_normal, float sharpness = 4.0) {
    float3 w;
    if (sharpness == 4.0) {
        let n2 = world_normal * world_normal;
        w = n2*n2;
    } else {
        w = pow(abs(world_normal),float3(max(sharpness,1.0)));
    }
    return w / max(dot(w,float3(1.0)),1e-12);
}
struct SglTriplanarUv { float2 uv_x; float2 uv_y; float2 uv_z; float3 axis_sign; };
SglTriplanarUv sgl_triplanar_uvs(float3 world_pos, float3 geom_normal, float uv_scale) {
    let p = world_pos * uv_scale;
    let s = select(geom_normal >= float3(0.0), float3(1.0), float3(-1.0));
    // Flip horizontal U on negative-facing axes so textures never mirror-read backwards,
    // and keep -V along the world axis normal's bitangent (+Y normal-map convention).
    return SglTriplanarUv(
        float2(-s.x * p.z, -p.y), // X-axis plane: +U = -sign(nx)*Z, -V = +Y
        float2(p.x, s.y * p.z),   // Y-axis plane: +U = +X,          -V = -sign(ny)*Z
        float2(s.z * p.x, -p.y),  // Z-axis plane: +U = +sign(nz)*X, -V = +Y
        s
    );
}

float3 sgl_triplanar_blend_udn(float3 n, float3 tx, float3 ty, float3 tz, float3 w, float strength = 1.0) {
    let s = select(n >= float3(0.0),float3(1.0),float3(-1.0));
    let d = w.x*float3(0,tx.y,-s.x*tx.x) + w.y*float3(ty.x,0,-s.y*ty.y) + w.z*float3(s.z*tz.x,tz.y,0);
    return normalize(n + strength*(d-n*dot(d,n)));
}
float3 sgl_triplanar_blend_whiteout(float3 n, float3 tx, float3 ty, float3 tz, float3 w, float strength = 1.0) {
    let s = select(n >= float3(0.0),float3(1.0),float3(-1.0));
    let wx = float3(max(tx.z,0.0)*n.x,n.y+strength*tx.y,n.z-strength*s.x*tx.x);
    let wy = float3(n.x+strength*ty.x,max(ty.z,0.0)*n.y,n.z-strength*s.y*ty.y);
    let wz = float3(n.x+strength*s.z*tz.x,n.y+strength*tz.y,max(tz.z,0.0)*n.z);
    let v = w.x*wx + w.y*wy + w.z*wz;
    return select(dot(v,v)>1e-12,v*rsqrt(max(dot(v,v),1e-12)),n);
}
