// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/Common/private/ComputeBlueNoiseTexture.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.

#include "BasicStructures.slang"
#if !BLUE_NOISE_COMPUTE
#include "FullScreenTriangleVS.slang"
#endif
#include "PostFX_Common.slang"

#define HILBERT_LEVEL 7u
#define HILBERT_WIDTH (1u << HILBERT_LEVEL)

struct PSOutput
{
    float2 BlueNoiseXY : SV_Target0;
    float2 BlueNoiseZW : SV_Target1;
};

[[vk::binding(0, 0)]] Texture2D<uint4> g_SobolBuffer;
[[vk::binding(1, 0)]] Texture2D<uint4> g_ScramblingTileBuffer;

// Blue Noise Sampler by Eric Heitz. Returns a value in the range [0, 1].
float SampleRandomNumber(uint2 PixelCoord_, uint SampleDimension_)
{
    // Wrap arguments
    let PixelCoord = PixelCoord_ & uint2(127u);
    let SampleDimension = SampleDimension_ & 255u;

    // Fetch value in sequence
    var Value = HlslLoadUint(g_SobolBuffer, int2(uint2(SampleDimension, 0u)), 0).x;

    // If the dimension is optimized, xor sequence value based on optimized scrambling
    let OriginalIndex = (SampleDimension % 8u) + (PixelCoord.x + PixelCoord.y * 128u) * 8u;
    Value = Value ^ HlslLoadUint(g_ScramblingTileBuffer, int2(uint2(OriginalIndex % 512u, OriginalIndex / 512u)), 0).x; // TODO: AMD doesn't support integer division

    return (float(Value) + 0.5f) / 256.0f;
}

uint HilbertIndex(uint2 PixelCoord_)
{
    var PixelCoord = PixelCoord_ & uint2(HILBERT_WIDTH - 1u);
    var Index = 0u;
    for (var CurLevel = HILBERT_WIDTH / 2u; CurLevel > 0u; CurLevel /= 2u)
    {
        let RegionX = uint((PixelCoord.x & CurLevel) > 0u);
        let RegionY = uint((PixelCoord.y & CurLevel) > 0u);
        Index += CurLevel * CurLevel * ((3u * RegionX) ^ RegionY);
        if (RegionY == 0u)
        {
            if (RegionX == 1u)
            {
                PixelCoord.x = uint((HILBERT_WIDTH - 1u)) - PixelCoord.x;
                PixelCoord.y = uint((HILBERT_WIDTH - 1u)) - PixelCoord.y;
            }

            let Temp = PixelCoord.x;
            PixelCoord.x = PixelCoord.y;
            PixelCoord.y = Temp;
        }
    }
    return Index;
}

// Roberts R1 sequence see - https://extremelearning.com.au/unreasonable-effectiveness-of-quasirandom-sequences/
float2 SampleRandomVector2D(uint2 PixelCoord, uint FrameIndex)
{
    let G = 1.61803398875f;
    let Alpha = 0.5 + (1.0 / G) * float(FrameIndex & 0xFFu);
    return float2(
        frac(SampleRandomNumber(PixelCoord, 0u) + Alpha),
        frac(SampleRandomNumber(PixelCoord, 1u) + Alpha)
    );
}

// R2 sequence - see http://extremelearning.com.au/unreasonable-effectiveness-of-quasirandom-sequences/
float2 SampleRandomVector1D1D(uint2 PixelCoord, uint FrameIndex)
{
    var Index = (HilbertIndex(PixelCoord) + FrameIndex);
    Index += 288u * (FrameIndex & (HILBERT_WIDTH - 1u));

    let G = 1.32471795724474602596;
    let Alpha = float2(1.0 / G, 1.0 / (G * G));
    return frac(float2(0.5, 0.5) + float(Index) * Alpha);
}

#if BLUE_NOISE_COMPUTE
// Direct Metal can write RG8Unorm. WebGPU without adapter-specific
// storage formats uses the same sequences in a two-target draw.
[[vk::binding(2, 0)]] ConstantBuffer<uint> g_FrameIndex;
[[vk::binding(3, 0)]] [format("rg8")] WTexture2D<float4> g_NoiseXY;
[[vk::binding(4, 0)]] [format("rg8")] WTexture2D<float4> g_NoiseZW;

[shader("compute")]
[numthreads(8, 8, 1)]
void ComputeBlueNoiseTexture(uint3 pixel : SV_DispatchThreadID)
{
    g_NoiseXY.Store(pixel.xy, float4(SampleRandomVector2D(pixel.xy, g_FrameIndex), 0, 1));
    g_NoiseZW.Store(pixel.xy, float4(SampleRandomVector1D1D(pixel.xy, g_FrameIndex), 0, 1));
}
#else
[shader("fragment")]
PSOutput ComputeBlueNoiseTexturePS(FullScreenTriangleVSOutput VSOut)
{
    let FrameIndex = VSOut.uInstID;

    PSOutput Output = {};
    Output.BlueNoiseXY = SampleRandomVector2D(uint2(VSOut.f4PixelPos.xy), FrameIndex);
    Output.BlueNoiseZW = SampleRandomVector1D1D(uint2(VSOut.f4PixelPos.xy), FrameIndex);
    return Output;
}
#endif
