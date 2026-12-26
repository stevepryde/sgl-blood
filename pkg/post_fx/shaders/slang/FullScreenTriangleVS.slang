// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/Common/private/FullScreenTriangleVS.fx
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.

#include "HLSLDefinitions.slang"
#include "FullScreenTriangleVSOutput.slang"

[shader("vertex")]
FullScreenTriangleVSOutput FullScreenTriangleVS(uint VertexId : SV_VertexID,
                        uint InstID : SV_VulkanInstanceID)
{
    FullScreenTriangleVSOutput VSOut = {};

    float2 PosXY[3];
    PosXY[0] = float2(-1.0, -1.0);
    PosXY[1] = float2(-1.0, 3.0);
    PosXY[2] = float2(3.0, -1.0);

    let f2XY = PosXY[VertexId % 3u];

    VSOut.f2NormalizedXY = f2XY;
    // We use VertexId trick on old hardware that does not support BaseInstance.
    VSOut.uInstID = (InstID != 0u ? InstID : VertexId / 3u);

    // Write 0 to the depth buffer
    // NDC_MIN_Z ==  0 in DX
    // NDC_MIN_Z == -1 in GL
    let z = NDC_MIN_Z;

    VSOut.f4PixelPos = float4(f2XY, z, 1.0);
    return VSOut;
}
