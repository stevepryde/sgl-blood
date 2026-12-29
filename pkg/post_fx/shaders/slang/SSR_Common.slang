// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/PostProcess/ScreenSpaceReflection/private/SSR_Common.fxh
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.
// VanDerCorputSequenceBase2, HammersleySequence, VogelDiskSample and
// MapSquareToDisk are unused by the passes and omitted.

#ifndef _SSR_COMMON_FXH_
#define _SSR_COMMON_FXH_

#include "PostFX_Common.slang"

// A fixed depth convention is required when it selects a storage format.
// Other passes can specialize it without changing their bindings.
#ifndef SSR_OPTION_INVERTED_DEPTH
[[vk::constant_id(0)]] const bool SSR_OPTION_INVERTED_DEPTH = false;
#endif

#define DepthFarPlane (bool(SSR_OPTION_INVERTED_DEPTH) ? 0.0 : 1.0)

float ClosestDepth(float a, float b)
{
    return bool(SSR_OPTION_INVERTED_DEPTH) ? max(a, b) : min(a, b);
}

// PROVENANCE.md DFX-61: background is the far plane's own depth, or beyond
// it, whatever the near plane. Upstream's 1e-6 margin is reached at a view
// depth the near plane sets (909 m with a 1 mm near plane and a 10 km far one).
// DFX-71: the far plane lies `FarPlaneDepth` (the attributes', or the
// constants' for a previous depth) short of the depth buffer's own, so a
// depth buffer whose projection has none still has one here.
bool IsBackground(float Depth, float FarPlaneDepth)
{
    return bool(SSR_OPTION_INVERTED_DEPTH) ? Depth <= DepthFarPlane + FarPlaneDepth
                                           : Depth >= DepthFarPlane - FarPlaneDepth;
}

bool IsReflectionSample(float Roughness, float Depth, float RoughnessThreshold, float FarPlaneDepth)
{
    return Roughness <= RoughnessThreshold && !IsBackground(Depth, FarPlaneDepth);
}

// PROVENANCE.md DFX-62, DFX-72: whether a texel of the mask
// (ComputeStencilMaskAndExtractRoughnessCS: the roughness in R, the 0/1
// eligibility in G) holds a pixel the effect traces. Passes after the mask
// take eligibility from it rather than re-testing the 8-bit roughness.
bool IsMaskedReflectionSample(float4 MaskTexel)
{
    return MaskTexel.g > 0.5;
}

// DFX-58: tracing and spatial reuse must agree on the full-resolution
// receiver, even when the preferred pixel of a half-resolution quad is masked.
float4 SelectReflectionPixel(Texture2D<float4> Mask, int2 Ray, bool HalfResolution, int2 ViewportSize, out int2 Pixel)
{
    Pixel = Ray;
    if (!HalfResolution) {
        return HlslLoad(Mask, Pixel, 0);
    }
    let Preferred = ComputeHalfResolutionOffset(uint2(Ray));
    for (var Offset = 0u; Offset < 4u; Offset++) {
        let Index = (Preferred + Offset) & 3u;
        Pixel = min(2 * Ray + int2(int(Index & 1u), int(Index >> 1u)), ViewportSize - 1);
        let SampleMask = HlslLoad(Mask, Pixel, 0);
        if (IsMaskedReflectionSample(SampleMask)) {
            return SampleMask;
        }
    }
    return float4(0.0);
}

bool IsMirrorReflection(float Roughness)
{
    return Roughness < 0.01;
}

// IEEE binary16 quantizer that preserves subnormals down to 2^-24 across
// Metal, Vulkan (where SPIR-V OpQuantizeToF16 mandates subnormal FTZ), and DX12.
float RoundToBinary16(float x)
{
    if (abs(x) < 6.103515625e-5) {
        return round(x * 16777216.0) * (1.0 / 16777216.0);
    }
#ifdef SGL_NATIVE_SPIRV
    return RoundToBinary16Pair(float2(x, 0.0)).x;
#else
    return f16tof32(f32tof16(x));
#endif
}

#endif // _SSR_COMMON_FXH_
