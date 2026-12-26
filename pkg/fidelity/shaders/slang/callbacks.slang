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

// Pass declarations follow kernels.blood in layout order within each resource
// class. Slang uses declaration order for Metal and explicit bindings for WGSL.
// Bounds checks preserve HLSL's zero out-of-range loads and discarded stores;
// WGSL's robust access may otherwise select an in-range texel.
#include "resources.slang"
#include "ffx_core.slang"
#include "ffx_core_storage.slang"
#ifdef BIND_CB_FSR3UPSCALER
struct cbFSR3Upscaler_t
{
    int2 iRenderSize;
    int2 iPreviousFrameRenderSize;

    int2 iUpscaleSize;
    int2 iPreviousFrameUpscaleSize;

    int2 iMaxRenderSize;
    int2 iMaxUpscaleSize;

    float4 fDeviceToViewDepth;

    float2 fJitter;
    float2 fPreviousFrameJitter;

    float2 fMotionVectorScale;
    float2 fDownscaleFactor;

    float2 fMotionVectorJitterCancellation;
    float fTanHalfFOV;
    float fJitterSequenceLength;

    float fDeltaTime;
    float fDeltaPreExposure;
    float fViewSpaceToMetersFactor;
    float fFrameIndex;

    float fVelocityFactor;
    float fReactivenessScale;
    float fShadingChangeScale;
    float fAccumulationAddedPerFrame;
    float fMinDisocclusionAccumulation;
};

/* Define getter functions in the order they are defined in the CB! */
int2 RenderSize()
{
    return cbFSR3Upscaler.iRenderSize;
}

int2 PreviousFrameRenderSize()
{
    return cbFSR3Upscaler.iPreviousFrameRenderSize;
}

int2 MaxRenderSize()
{
    return cbFSR3Upscaler.iMaxRenderSize;
}

int2 UpscaleSize()
{
    return cbFSR3Upscaler.iUpscaleSize;
}

int2 PreviousFrameUpscaleSize()
{
    return cbFSR3Upscaler.iPreviousFrameUpscaleSize;
}

float2 Jitter()
{
    return cbFSR3Upscaler.fJitter;
}

float2 PreviousFrameJitter()
{
    return cbFSR3Upscaler.fPreviousFrameJitter;
}

float4 DeviceToViewSpaceTransformFactors()
{
    return cbFSR3Upscaler.fDeviceToViewDepth;
}

float2 MotionVectorScale()
{
    return cbFSR3Upscaler.fMotionVectorScale;
}

float2 DownscaleFactor()
{
    return cbFSR3Upscaler.fDownscaleFactor;
}

float2 MotionVectorJitterCancellation()
{
    return cbFSR3Upscaler.fMotionVectorJitterCancellation;
}

float JitterSequenceLength()
{
    return cbFSR3Upscaler.fJitterSequenceLength;
}

float DeltaTime()
{
    return cbFSR3Upscaler.fDeltaTime;
}

float DeltaPreExposure()
{
    return cbFSR3Upscaler.fDeltaPreExposure;
}

float ViewSpaceToMetersFactor()
{
    return cbFSR3Upscaler.fViewSpaceToMetersFactor;
}

float FrameIndex()
{
    return cbFSR3Upscaler.fFrameIndex;
}

float VelocityFactor()
{
    return cbFSR3Upscaler.fVelocityFactor;
}

float AccumulationAddedPerFrame()
{
    return cbFSR3Upscaler.fAccumulationAddedPerFrame;
}

float MinDisocclusionAccumulation()
{
    return cbFSR3Upscaler.fMinDisocclusionAccumulation;
}

#endif // #ifdef BIND_CB_FSR3UPSCALER
#ifdef BIND_CB_RCAS
struct cbRCAS_t
{
    uint4 rcasConfig;
};

uint4 RCASConfig()
{
    return cbRCAS.rcasConfig;
}
#endif // #ifdef BIND_CB_RCAS
#ifdef BIND_CB_REACTIVE
struct cbGenerateReactive_t
{
    float gen_reactive_scale;
    float gen_reactive_threshold;
    float gen_reactive_binaryValue;
    uint gen_reactive_flags;
};

float GenReactiveScale()
{
    return cbGenerateReactive.gen_reactive_scale;
}

float GenReactiveThreshold()
{
    return cbGenerateReactive.gen_reactive_threshold;
}

float GenReactiveBinaryValue()
{
    return cbGenerateReactive.gen_reactive_binaryValue;
}

uint GenReactiveFlags()
{
    return cbGenerateReactive.gen_reactive_flags;
}
#endif // #ifdef BIND_CB_REACTIVE
#ifdef BIND_CB_SPD
// Only the 16-byte prefix is needed. Including two unused size words
// would round the 24-byte SDK binding up to 32 bytes in std140.
struct cbSPD_t
{
    uint mips;
    uint numWorkGroups;
    uint2 workGroupOffset;
};

uint MipCount()
{
    return cbSPD.mips;
}

uint NumWorkGroups()
{
    return cbSPD.numWorkGroups;
}

uint2 WorkGroupOffset()
{
    return cbSPD.workGroupOffset;
}

#endif // #ifdef BIND_CB_SPD
#ifdef BIND_SRV_SPD_MIPS
int2 GetSPDMipDimensions(uint uMipLevel)
{
    return int2(textureDimensions(r_spd_mips, uMipLevel));
}

float2 SampleSPDMipLevel(float2 fUV, uint mipLevel)
{
    return r_spd_mips.SampleLevel(s_LinearClamp, fUV, float(mipLevel)).xy;
}
#endif

#ifdef BIND_SRV_INPUT_DEPTH
float LoadInputDepth(uint2 iPxPos)
{
    // The caller clamps the position to the active viewport.
    return r_input_depth[iPxPos].x;
}

#endif

#ifdef BIND_SRV_REACTIVE_MASK
float LoadReactiveMask(uint2 iPxPos)
{
    // Even a 1×1 mask must return zero outside its own extent.
    let size = textureDimensions(r_reactive_mask);
    let value = r_reactive_mask[min(iPxPos, size - 1u)].x;
    return all(iPxPos < size) ? value * cbFSR3Upscaler.fReactivenessScale : 0.0f;
}

#endif

#ifdef BIND_SRV_TRANSPARENCY_AND_COMPOSITION_MASK
int2 GetTransparencyAndCompositionMaskResourceDimensions()
{
    return int2(textureDimensions(r_transparency_and_composition_mask));
}

float SampleTransparencyAndCompositionMask(float2 fUV)
{
    return r_transparency_and_composition_mask.SampleLevel(s_LinearClamp, fUV, 0).x;
}
#endif

#ifdef BIND_SRV_INPUT_COLOR
float3 LoadInputColor(uint2 iPxPos)
{
    if (ffxOutside(int2(iPxPos), textureDimensions(r_input_color_jittered))) {
        return float3(0);
    }
    return r_input_color_jittered[iPxPos].rgb;
}

#endif

#ifdef BIND_SRV_INPUT_MOTION_VECTORS
float2 LoadInputMotionVector(uint2 iPxDilatedMotionVectorPos)
{
    float2 fSrcMotionVector = float2(0);
    if (!ffxOutside(int2(iPxDilatedMotionVectorPos), textureDimensions(r_input_motion_vectors))) {
        fSrcMotionVector = r_input_motion_vectors[iPxDilatedMotionVectorPos].xy;
    }

    float2 fUvMotionVector = fSrcMotionVector * MotionVectorScale();

#if JITTERED_MOTION_VECTORS
    fUvMotionVector -= MotionVectorJitterCancellation();
#endif

    return fUvMotionVector;
}
#endif

#ifdef BIND_SRV_INTERNAL_UPSCALED
float4 LoadHistory(uint2 iPxHistory)
{
    // All taps are clamped to the active viewport before this load.
    return r_internal_upscaled_color[iPxHistory];
}

float4 SampleHistory(float2 fUV)
{
    return r_internal_upscaled_color.SampleLevel(s_LinearClamp, fUV, 0);
}
#endif

#ifdef BIND_UAV_LUMA_HISTORY
void StoreLumaHistory(uint2 iPxPos, float4 fLumaHistory)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_luma_history))) {
        rw_luma_history.Store(iPxPos, float4(fLumaHistory));
    }
}
#endif

#ifdef BIND_SRV_LUMA_HISTORY
float4 SampleLumaHistory(float2 fUV)
{
    return r_luma_history.SampleLevel(s_LinearClamp, fUV, 0);
}
#endif

#ifdef BIND_SRV_RCAS_INPUT
float4 LoadRCAS_Input(int2 iPxPos)
{
    if (ffxOutside(int2(iPxPos), textureDimensions(r_rcas_input))) {
        return float4(0);
    }
    return r_rcas_input[iPxPos];
}

#endif

#ifdef BIND_UAV_INTERNAL_UPSCALED
void StoreInternalColorAndWeight(uint2 iPxPos, float4 fColorAndWeight)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_internal_upscaled_color))) {
        rw_internal_upscaled_color.Store(iPxPos, float4(fColorAndWeight));
    }
}
#endif

#ifdef BIND_UAV_UPSCALED_OUTPUT
// WGSL requires a concrete storage texel format for the application's output.

void StoreUpscaledOutput(uint2 iPxPos, float3 fColor)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_upscaled_output))) {
        rw_upscaled_output.Store(iPxPos, float4(fColor, 1.f));
    }
}
#endif

#ifdef BIND_SRV_ACCUMULATION
float SampleAccumulation(float2 fUV)
{
    return r_accumulation.SampleLevel(s_LinearClamp, fUV, 0).x;
}
#endif

#ifdef BIND_UAV_ACCUMULATION
void StoreAccumulation(uint2 iPxPos, float fAccumulation)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_accumulation))) {
        rw_accumulation.Store(iPxPos, float4(fAccumulation));
    }
}
#endif

#ifdef BIND_SRV_SHADING_CHANGE
float SampleShadingChange(float2 fUV)
{
    return r_shading_change.SampleLevel(s_LinearClamp, fUV, 0).x * cbFSR3Upscaler.fShadingChangeScale;
}
#endif

#ifdef BIND_UAV_SHADING_CHANGE
void StoreShadingChange(uint2 iPxPos, float fShadingChange)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_shading_change))) {
        rw_shading_change.Store(iPxPos, float4(fShadingChange));
    }
}
#endif

#ifdef BIND_SRV_FARTHEST_DEPTH
float LoadFarthestDepth(uint2 iPxPos)
{
    if (ffxOutside(int2(iPxPos), textureDimensions(r_farthest_depth))) {
        return float(0);
    }
    return r_farthest_depth[iPxPos].x;
}

#endif

#ifdef BIND_UAV_FARTHEST_DEPTH
void StoreFarthestDepth(uint2 iPxPos, float fDepth)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_farthest_depth))) {
        rw_farthest_depth.Store(iPxPos, float4(fDepth));
    }
}
#endif

#ifdef BIND_SRV_FARTHEST_DEPTH_MIP1
int2 GetFarthestDepthMip1ResourceDimensions()
{
    return int2(textureDimensions(r_farthest_depth_mip1));
}

float SampleFarthestDepthMip1(float2 fUV)
{
    return r_farthest_depth_mip1.SampleLevel(s_LinearClamp, fUV, 0).x;
}
#endif

#ifdef BIND_UAV_FARTHEST_DEPTH_MIP1
void StoreFarthestDepthMip1(uint2 iPxPos, float fDepth)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_farthest_depth_mip1))) {
        rw_farthest_depth_mip1.Store(iPxPos, float4(fDepth));
    }
}
#endif

#ifdef BIND_SRV_CURRENT_LUMA
float LoadCurrentLuma(uint2 iPxPos)
{
    // All taps are clamped to the active viewport before this load.
    return r_current_luma[iPxPos].x;
}

#ifndef BIND_CB_SPD
float SampleCurrentLuma(float2 uv)
{
    return r_current_luma.SampleLevel(s_LinearClamp, uv, 0).x;
}
#endif
#endif

#ifdef BIND_UAV_CURRENT_LUMA
void StoreCurrentLuma(uint2 iPxPos, float fLuma)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_current_luma))) {
        rw_current_luma.Store(iPxPos, float4(fLuma));
    }
}
#endif

#ifdef BIND_SRV_LUMA_INSTABILITY
float SampleLumaInstability(float2 uv)
{
    return r_luma_instability.SampleLevel(s_LinearClamp, uv, 0).x;
}
#endif

#ifdef BIND_UAV_LUMA_INSTABILITY
void StoreLumaInstability(uint2 iPxPos, float fLumaInstability)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_luma_instability))) {
        rw_luma_instability.Store(iPxPos, float4(fLumaInstability));
    }
}
#endif

#ifdef BIND_SRV_PREVIOUS_LUMA
float LoadPreviousLuma(uint2 iPxPos)
{
    // All taps are clamped to the active viewport before this load.
    return r_previous_luma[iPxPos].x;
}

#endif

#ifdef BIND_UAV_NEW_LOCKS
// WebGPU's core read-write formats are 32-bit: r32float holds the value the
// R8_UNORM texel would return (StoreNewLocks).

float LoadRwNewLocks(uint2 iPxPos)
{
    if (ffxOutside(int2(iPxPos), textureDimensions(rw_new_locks))) {
        return float(0);
    }
    return rw_new_locks[iPxPos].x;
}

void StoreNewLocks(uint2 iPxPos, float newLock)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_new_locks))) {
        rw_new_locks[iPxPos] = float4(ffxUnorm8(newLock));
    }
}
#endif

#ifdef BIND_SRV_RECONSTRUCTED_PREV_NEAREST_DEPTH
float LoadReconstructedPrevDepth(uint2 iPxPos)
{
    // The caller clamps the position to the active viewport.
    return asfloat(r_reconstructed_previous_nearest_depth[iPxPos].x);
}
#endif

#ifdef BIND_UAV_RECONSTRUCTED_PREV_NEAREST_DEPTH
// Atomic depth is tightly packed at the maximum render width.
void StoreReconstructedDepth(uint2 iPxSample, float fDepth)
{
    uint uDepth = asuint(fDepth);

    // WGSL: the buffer has no rows; a position outside the texture would
    // land on another texel's word.
    if (ffxOutside(int2(iPxSample), uint2(MaxRenderSize()))) {
        return;
    }
    uint uTexel = iPxSample.y * uint(MaxRenderSize().x) + iPxSample.x;
    #if INVERTED_DEPTH
        rw_reconstructed_previous_nearest_depth[uTexel].max(uDepth);
    #else
        rw_reconstructed_previous_nearest_depth[uTexel].min(uDepth); // min for standard, max for inverted depth
    #endif
}

#endif

#ifdef BIND_UAV_DILATED_DEPTH
void StoreDilatedDepth(uint2 iPxPos, float fDepth)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_dilated_depth))) {
        rw_dilated_depth.Store(iPxPos, float4(fDepth));
    }
}
#endif

#ifdef BIND_UAV_DILATED_MOTION_VECTORS
void StoreDilatedMotionVector(uint2 iPxPos, float2 fMotionVector)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_dilated_motion_vectors))) {
        rw_dilated_motion_vectors.Store(iPxPos, float4(fMotionVector, 0.0f, 0.0f));
    }
}
#endif

#ifdef BIND_SRV_DILATED_MOTION_VECTORS
float2 LoadDilatedMotionVector(uint2 iPxInput)
{
    if (ffxOutside(int2(iPxInput), textureDimensions(r_dilated_motion_vectors))) {
        return float2(0);
    }
    return r_dilated_motion_vectors[iPxInput].xy;
}

#ifndef BIND_CB_SPD
float2 SampleDilatedMotionVector(float2 fUV)
{
    return r_dilated_motion_vectors.SampleLevel(s_LinearClamp, fUV, 0).xy;
}
#endif
#endif

#ifdef BIND_SRV_DILATED_DEPTH
float LoadDilatedDepth(uint2 iPxInput)
{
    if (ffxOutside(int2(iPxInput), textureDimensions(r_dilated_depth))) {
        return float(0);
    }
    return r_dilated_depth[iPxInput].x;
}

float SampleDilatedDepth(float2 fUV)
{
    return r_dilated_depth.SampleLevel(s_LinearClamp, fUV, 0).x;
}
#endif

#ifdef BIND_SRV_INPUT_EXPOSURE
float Exposure()
{
    float exposure = r_input_exposure[uint2(0, 0)].x;

    if (exposure == 0.0f) {
        exposure = 1.0f;
    }

    return exposure;
}
#endif

#ifdef BIND_SRV_DILATED_REACTIVE_MASKS
float4 SampleDilatedReactiveMasks(float2 fUV)
{
    return r_dilated_reactive_masks.SampleLevel(s_LinearClamp, fUV, 0);
}
#endif

#ifdef BIND_UAV_DILATED_REACTIVE_MASKS
void StoreDilatedReactiveMasks(uint2 iPxPos, float4 fDilatedReactiveMasks)
{
    if (!ffxOutside(int2(iPxPos), textureDimensions(rw_dilated_reactive_masks))) {
        rw_dilated_reactive_masks.Store(iPxPos, float4(fDilatedReactiveMasks));
    }
}
#endif

#ifdef BIND_SRV_INPUT_OPAQUE_ONLY
float3 LoadOpaqueOnly(int2 iPxPos)
{
    if (ffxOutside(int2(iPxPos), textureDimensions(r_input_opaque_only))) {
        return float3(0);
    }
    return r_input_opaque_only[iPxPos].xyz;
}
#endif

#ifdef BIND_UAV_AUTOREACTIVE
// WGSL: the reactive pass's direct RWTexture assignment uses this callback.
void StoreAutoReactive(int2 iPxPos, float fReactive)
{
    if (!ffxOutside(iPxPos, textureDimensions(rw_output_autoreactive))) {
        rw_output_autoreactive.Store(iPxPos, float4(fReactive));
    }
}
#endif

#ifdef BIND_UAV_FRAME_INFO
// WebGPU's core read-write formats have one component: the backend allocates
// the 1x1 texture as r32float 4x1, a texel a component.

float4 LoadFrameInfo()
{
    return float4(rw_frame_info[int2(0, 0)].x, rw_frame_info[int2(1, 0)].x,
                        rw_frame_info[int2(2, 0)].x, rw_frame_info[int2(3, 0)].x);
}

void StoreFrameInfo(float4 fInfo)
{
    rw_frame_info[int2(0, 0)] = float4(fInfo.x);
    rw_frame_info[int2(1, 0)] = float4(fInfo.y);
    rw_frame_info[int2(2, 0)] = float4(fInfo.z);
    rw_frame_info[int2(3, 0)] = float4(fInfo.w);
}
#endif

#ifdef BIND_UAV_SPD_MIPS_LEVEL_0
// The shading-change pyramid writes six individually bound mip views.
void StorePyramid(int2 iPxPos, float2 outValue, uint index)
{
    switch (index) {
        case 0u: {
            if (!ffxOutside(iPxPos, textureDimensions(rw_spd_mip0))) { rw_spd_mip0.Store(iPxPos, float4(outValue, 0, 0)); }
            break;
        }
        case 1u: {
            if (!ffxOutside(iPxPos, textureDimensions(rw_spd_mip1))) { rw_spd_mip1.Store(iPxPos, float4(outValue, 0, 0)); }
            break;
        }
        case 2u: {
            if (!ffxOutside(iPxPos, textureDimensions(rw_spd_mip2))) { rw_spd_mip2.Store(iPxPos, float4(outValue, 0, 0)); }
            break;
        }
        case 3u: {
            if (!ffxOutside(iPxPos, textureDimensions(rw_spd_mip3))) { rw_spd_mip3.Store(iPxPos, float4(outValue, 0, 0)); }
            break;
        }
        case 4u: {
            if (!ffxOutside(iPxPos, textureDimensions(rw_spd_mip4))) { rw_spd_mip4.Store(iPxPos, float4(outValue, 0, 0)); }
            break;
        }
        case 5u: {
            if (!ffxOutside(iPxPos, textureDimensions(rw_spd_mip5))) { rw_spd_mip5.Store(iPxPos, float4(outValue, 0, 0)); }
            break;
        }
        default: {}
    }
}
#endif

#ifdef BIND_UAV_SPD_GLOBAL_ATOMIC
void SPD_ResetAtomicCounter()
{
    rw_spd_global_atomic[0].store(0u);
}
#endif
