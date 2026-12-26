// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/Common/private/FullScreenTriangleVSOutput.fxh
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.

struct FullScreenTriangleVSOutput
{
    float4 f4PixelPos : SV_Position; // Pixel position on the screen
    float2 f2NormalizedXY : TEXCOORD0; // Normalized device XY coordinates [-1,1]x[-1,1]
    // WGSL: integer stage variables are flat-interpolated.
    nointerpolation uint uInstID : TEXCOORD1;
};
