// SPDX-License-Identifier: MIT OR Apache-2.0
// Slang port of DiligentFX Shaders/Common/public/BasicStructures.fxh
// (https://github.com/DiligentGraphics/DiligentFX, revision
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b). Copyright Diligent Graphics LLC,
// licensed under the Apache License, Version 2.0 (vendor/DiligentFX/License.txt).
// Modified: translated from HLSL via WGSL to Slang; see crates/sgl-post-fx/README.md.
// CascadeAttribs, ShadowMapAttribs and LightAttribs are unused by the ported
// passes and omitted. The layout equals the HLSL constant buffer layout (576
// bytes), src/structures.rs mirrors it.

#ifndef _BASIC_STRUCTURES_FXH_
#define _BASIC_STRUCTURES_FXH_

#include "ShaderDefinitions.slang"

struct CameraAttribs
{
    float4 f4Position; // Camera world position
    float4 f4ViewportSize; // (width, height, 1/width, 1/height)

    float fNearPlaneZ;
    float fFarPlaneZ; // fNearPlaneZ < fFarPlaneZ
    float fNearPlaneDepth;
    float fFarPlaneDepth;

    // Tight scene bounds
    float fSceneNearZ;
    float fSceneFarZ; // fSceneNearZ < fSceneFarZ
    float fSceneNearDepth;
    float fSceneFarDepth;

    float fHandness; // +1.0 for right-handed coordinate system, -1.0 for left-handed
    uint uiFrameIndex;
    float Padding0;
    float Padding1;

    // Distance to the point of focus
    float fFocusDistance;
    // Ratio of the aperture (known as f-stop or f-number)
    float fFStop;
    // Distance between the lens and the film in mm
    float fFocalLength;
    // Sensor width in mm
    float fSensorWidth;

    // Sensor height in mm
    float fSensorHeight;
    // Exposure adjustment as a log base-2 value.
    float fExposure;
    // TAA jitter
    float2 f2Jitter;

    float4x4 mView;
    float4x4 mProj;
    float4x4 mViewProj;
    float4x4 mViewInv;
    float4x4 mProjInv;
    float4x4 mViewProjInv;

    float4 f4ExtraData[5]; // Any appliation-specific data
};

#endif //_BASIC_STRUCTURES_FXH_
