// SPDX-License-Identifier: MIT
// This file is part of the FidelityFX SDK.
//
// Copyright (C) 2024 Advanced Micro Devices, Inc.
// Copyright (c) 2026 Steve Pryde (Rust/WGSL port and tooling).
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files(the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and /or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions :
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

void ReconstructPrevDepth(int2 iPxPos, float fDepth, float2 fMotionVector_)
{
    float2 fMotionVector = fMotionVector_;
    float fNearestDepthInMeters = min(GetViewSpaceDepthInMeters(fDepth), FSR3UPSCALER_FP16_MAX);
    float fReconstructedDeptMvThreshold = ReconstructedDepthMvPxThreshold(fNearestDepthInMeters);

    // Discard small mvs
    fMotionVector *= float(Get4KVelocity(fMotionVector) > fReconstructedDeptMvThreshold);

    float2 fUv = (float2(iPxPos) + float(0.5)) / float2(RenderSize());
    float2 fReprojectedUv = fUv + fMotionVector;
    BilinearSamplingData bilinearInfo = GetBilinearSamplingData(fReprojectedUv, RenderSize());

    // Project current depth into previous frame locations.
    // Push to all pixels having some contribution if reprojection is using bilinear logic.
    [ForceUnroll]
    for (int iSampleIndex = 0; iSampleIndex < 4; iSampleIndex++) {

        int2 iOffset = bilinearInfo.iOffsets[iSampleIndex];
        float fWeight = bilinearInfo.fWeights[iSampleIndex];

        if (fWeight > fReconstructedDepthBilinearWeightThreshold) {

            int2 iStorePos = bilinearInfo.iBasePos + iOffset;
            if (IsOnScreen(iStorePos, RenderSize())) {
                StoreReconstructedDepth(uint2(iStorePos), fDepth);
            }
        }
    }
}

struct DepthExtents
{
    float fNearest;
    int2 fNearestCoord;
    float fFarthest;
};

DepthExtents FindDepthExtents(int2 iPxPos)
{
    DepthExtents extents = {};
    static const int iSampleCount = 9;
    int2 iSampleOffsets[iSampleCount] = {
        int2(0,0),
        int2(1,0),
        int2(0,1),
        int2(0, -1),
        int2(-1,0),
        int2(-1,1),
        int2(1,1),
        int2(-1, -1),
        int2(1, -1),
    };

    // pull out the depth loads to allow SC to batch them
    float depth[9];
    int iSampleIndex = 0;

    [ForceUnroll]
    for (iSampleIndex = 0; iSampleIndex < iSampleCount; iSampleIndex++) {

        int2 iPos = iPxPos + iSampleOffsets[iSampleIndex];
        depth[iSampleIndex] = LoadInputDepth(uint2(clamp(iPos, int2(0), RenderSize() - 1)));
    }

    // find closest depth
    extents.fNearestCoord   = iPxPos;
    extents.fNearest        = depth[0];
    extents.fFarthest       = depth[0];

    [ForceUnroll]
    for (iSampleIndex = 1; iSampleIndex < iSampleCount; iSampleIndex++) {

        int2 iPos = iPxPos + iSampleOffsets[iSampleIndex];
        if (IsOnScreen(iPos, RenderSize())) {

            float fNdDepth = depth[iSampleIndex];
#if INVERTED_DEPTH
            let bIsNearer = fNdDepth > extents.fNearest;
#else
            let bIsNearer = fNdDepth < extents.fNearest;
#endif
            if (bIsNearer) {
#if INVERTED_DEPTH
                extents.fFarthest = min(extents.fFarthest, fNdDepth);
#else
                extents.fFarthest = max(extents.fFarthest, fNdDepth);
#endif
                extents.fNearestCoord   = iPos;
                extents.fNearest        = fNdDepth;
            }
        }
    }

    return extents;
}

float2 DilateMotionVector(int2 iPxPos, DepthExtents depthExtents)
{
#if LOW_RESOLUTION_MOTION_VECTORS
    int2 iSamplePos = iPxPos;
    int2 iMotionVectorPos = depthExtents.fNearestCoord;
#else
    int2 iSamplePos = ComputeHrPosFromLrPos(iPxPos);
    int2 iMotionVectorPos = ComputeHrPosFromLrPos(depthExtents.fNearestCoord);
#endif

    float2 fDilatedMotionVector = LoadInputMotionVector(uint2(iMotionVectorPos));

    return fDilatedMotionVector;
}

float GetCurrentFrameLuma(int2 iPxPos)
{
    //We assume linear data. if non-linear input (sRGB, ...),
    //then we should convert to linear first and back to sRGB on output.
    float3 fRgb = max(float3(0, 0, 0), LoadInputColor(uint2(iPxPos)));
    float fLuma = RGBToLuma(fRgb);

    return fLuma;
}

void PrepareInputs(int2 iPxPos)
{
    // SDK-P45: a motion vector in allocation padding could scatter depth
    // back into the last valid column or row of the previous frame.
    if (!IsOnScreen(iPxPos, RenderSize())) {
        return;
    }

    DepthExtents depthExtents = FindDepthExtents(iPxPos);
    float2 fDilatedMotionVector = DilateMotionVector(iPxPos, depthExtents);

    ReconstructPrevDepth(iPxPos, depthExtents.fNearest, fDilatedMotionVector);

    StoreDilatedMotionVector(uint2(iPxPos), fDilatedMotionVector);
    StoreDilatedDepth(uint2(iPxPos), depthExtents.fNearest);

    float fFarthestDepthInMeters = min(GetViewSpaceDepthInMeters(depthExtents.fFarthest), FSR3UPSCALER_FP16_MAX);
    StoreFarthestDepth(uint2(iPxPos), fFarthestDepthInMeters);

    float fLuma = GetCurrentFrameLuma(iPxPos);
    StoreCurrentLuma(uint2(iPxPos), fLuma);
}
