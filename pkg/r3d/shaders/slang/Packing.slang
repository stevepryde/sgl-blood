// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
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
