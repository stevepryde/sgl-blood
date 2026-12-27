// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#ifdef SGL_NATIVE_SPIRV
// Slang has no semantic for the workgroup count. Offline targets remap
// the grid parameter while SPIR-V can load the dispatch count directly.
uint3 dispatch_grid() {
    return spirv_asm { result:$$uint3 = OpLoad builtin(NumWorkgroups:uint3); };
}
#endif
uint2 textureDimensions(Texture2D<float4> tex) {
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 textureDimensions(Texture2D<uint4> tex) {
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 textureDimensions(DepthTexture2D tex) {
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 textureDimensions(WTexture2D<float4> tex) {
    uint w, h;
    tex.GetDimensions(w, h);
    return uint2(w, h);
}

uint2 textureDimensions(Texture2DArray<float4> tex) {
    uint w, h, z;
    tex.GetDimensions(w, h, z);
    return uint2(w, h);
}

uint3 textureDimensions(Texture3D<float4> tex) {
    uint w, h, z;
    tex.GetDimensions(w, h, z);
    return uint3(w, h, z);
}

uint2 textureDimensions(TextureCube<float4> tex) {
    uint w,h;
    tex.GetDimensions(w,h);
    return uint2(w,h);
}
uint2 textureDimensions(WTexture2DArray<float4> tex) {
    uint w,h,layers;
    tex.GetDimensions(w,h,layers);
    return uint2(w,h);
}
uint textureNumLayers(WTexture2DArray<float4> tex) {
    uint w,h,layers;
    tex.GetDimensions(w,h,layers);
    return layers;
}
uint2 textureDimensions(DepthTexture2DArray tex) {
    uint w,h,layers;
    tex.GetDimensions(w,h,layers);
    return uint2(w,h);
}

uint3 textureDimensions(WTexture3D<float4> tex) {
    uint w,h,z;
    tex.GetDimensions(w,h,z);
    return uint3(w,h,z);
}

uint2 textureDimensions(Texture2DArray<uint4> tex) {
    uint w,h,z;
    tex.GetDimensions(w,h,z);
    return uint2(w,h);
}

uint2 textureDimensions(WTexture2DArray<uint4> tex) {
    uint w,h,z;
    tex.GetDimensions(w,h,z);
    return uint2(w,h);
}
