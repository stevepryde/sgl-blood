// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentCore Graphics/ShaderTools/include/HLSLDefinitions.fxh
// (https://github.com/DiligentGraphics/DiligentCore, revision
// 18bfa7b7563a0ef5b5fe074d37c2e8304100e965), which Diligent prepends to every
// HLSL shader. Copyright Diligent Graphics LLC, licensed under the Apache
// License, Version 2.0 (vendor/DiligentCore/License.txt).
// Modified: translated from HLSL via WGSL to Slang, with the WGSL resource-access
// section at the end; see crates/sgl-post-fx/README.md and PROVENANCE.md.
// The relational and logical operator macros, BoolToFloat, the float4x4 and
// float2x2 MatrixFromRows overloads and VK_IMAGE_FORMAT are unused by the
// ported passes and omitted.

#ifndef _HLSL_DEFINITIONS_
#define _HLSL_DEFINITIONS_


#define NDC_MIN_Z 0.0 // Minimal z in the normalized device space

static const float3 F3NDC_XYZ_TO_UVD_SCALE = float3(0.5, -0.5, 1.0);

#ifdef SGL_NATIVE_SPIRV
// Slang's f32tof16 uses optional 16-bit arithmetic. Pack and unpack via
// 32-bit operands so the same rounding works on baseline Vulkan devices.
float2 RoundToBinary16Pair(float2 value)
{
    uint bits = spirv_asm { result:$$uint = OpExtInst glsl450 PackHalf2x16 $value; };
    return spirv_asm { result:$$float2 = OpExtInst glsl450 UnpackHalf2x16 $bits; };
}
#endif

float2 NormalizedDeviceXYToTexUV(float2 f2ProjSpaceXY)
{
    return float2(0.5,0.5) + float2(0.5,-0.5) * f2ProjSpaceXY.xy;
}

float2 TexUVToNormalizedDeviceXY(float2 TexUV)
{
    return (TexUV.xy - float2(0.5, 0.5)) * float2(2.0, -2.0);
}

float NormalizedDeviceZToDepth(float fNDC_Z)
{
    return fNDC_Z;
}

float DepthToNormalizedDeviceZ(float fDepth)
{
    return fDepth;
}

// Each row maps to a column of the original WGSL matrix. Use mul(v, M)
// for the column-vector transform M * v in the frame contract.

float3x3 MatrixFromRows_f3(float3 row0, float3 row1, float3 row2)
{
    return float3x3(row0, row1, row2);
}

uint2 dimensions(Texture2D<float4> tex)
{
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 dimensions(DepthTexture2D tex)
{
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 dimensions(WTexture2D<float4> tex)
{
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

// Preserve HLSL zero reads for out-of-range coordinates and mip levels
// on targets where an out-of-range texture load is undefined.
float4 HlslLoad(Texture2D<float4> Texture, int2 Location, int Mip)
{
    uint w, h, levels;
    Texture.GetDimensions(0, w, h, levels);
    if (Mip < 0 || uint(Mip) >= levels) {
        return float4(0.0);
    }
    if (Mip > 0) { Texture.GetDimensions(Mip, w, h, levels); }
    if (any(Location < 0) || any(uint2(Location) >= uint2(w, h))) {
        return float4(0.0);
    }
    return Texture.Load(int3(Location, Mip));
}

float HlslLoadDepth(DepthTexture2D Texture, int2 Location, int Mip)
{
    uint w, h, levels;
    Texture.GetDimensions(0, w, h, levels);
    if (Mip < 0 || uint(Mip) >= levels) {
        return 0.0;
    }
    if (Mip > 0) { Texture.GetDimensions(Mip, w, h, levels); }
    if (any(Location < 0) || any(uint2(Location) >= uint2(w, h))) {
        return 0.0;
    }
    return Texture.Load(int3(Location, Mip));
}

uint4 HlslLoadUint(Texture2D<uint4> Texture, int2 Location, int Mip)
{
    uint w, h, levels;
    Texture.GetDimensions(0, w, h, levels);
    if (Mip < 0 || uint(Mip) >= levels) {
        return uint4(0u);
    }
    if (Mip > 0) { Texture.GetDimensions(Mip, w, h, levels); }
    if (any(Location < 0) || any(uint2(Location) >= uint2(w, h))) {
        return uint4(0u);
    }
    return Texture.Load(int3(Location, Mip));
}

#endif // _HLSL_DEFINITIONS_
