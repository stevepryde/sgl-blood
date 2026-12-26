// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared startup and texture helpers for the native example hosts.
#pragma once
#include <webgpu/wgpu.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "demo.h"

#define HANDLE(ptr) ((uint64_t)(uintptr_t)(ptr))

static void check_blood(const char *operation, uint64_t result) {
    int code = blood_last_trap_code();
    if (code) {
        fprintf(stderr, "%s trapped (%d): %s\n", operation, code, blood_last_trap_msg());
        exit(1);
    }
    if (!result) {
        fprintf(stderr, "%s failed\n", operation);
        exit(1);
    }
}

static void fail_gpu(const char *operation, WGPUStringView message) {
    fprintf(stderr, "%s: %.*s\n", operation, (int)message.length, message.data ? message.data : "");
    exit(1);
}

static void adapter_ready(WGPURequestAdapterStatus status, WGPUAdapter adapter, WGPUStringView message,
                          void *result, void *unused) {
    (void)unused;
    if (status != WGPURequestAdapterStatus_Success) fail_gpu("request adapter", message);
    *(WGPUAdapter *)result = adapter;
}

static void device_ready(WGPURequestDeviceStatus status, WGPUDevice device, WGPUStringView message,
                         void *result, void *unused) {
    (void)unused;
    if (status != WGPURequestDeviceStatus_Success) fail_gpu("request device", message);
    *(WGPUDevice *)result = device;
}

static void device_error(WGPUDevice const *device, WGPUErrorType type, WGPUStringView message,
                         void *unused1, void *unused2) {
    (void)device; (void)type; (void)unused1; (void)unused2;
    fail_gpu("WebGPU", message);
}

static inline WGPUTextureView solid(WGPUDevice device, WGPUQueue queue,
                             WGPUTextureFormat format, const uint8_t rgba[4]) {
    WGPUTextureDescriptor d = WGPU_TEXTURE_DESCRIPTOR_INIT;
    d.format = format;
    d.size = (WGPUExtent3D){1, 1, 1};
    d.usage = WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst;
    WGPUTexture texture = wgpuDeviceCreateTexture(device, &d);
    WGPUTexelCopyTextureInfo dest = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    dest.texture = texture;
    WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    wgpuQueueWriteTexture(queue, &dest, rgba, 4, &layout, &d.size);
    WGPUTextureView view = wgpuTextureCreateView(texture, NULL);
    wgpuTextureRelease(texture);
    return view;
}

static WGPUAdapter request_adapter(WGPUInstance instance, const WGPURequestAdapterOptions *options) {
    WGPUAdapter adapter = NULL;
    WGPURequestAdapterCallbackInfo ra = WGPU_REQUEST_ADAPTER_CALLBACK_INFO_INIT;
    ra.mode = WGPUCallbackMode_AllowProcessEvents;
    ra.callback = adapter_ready;
    ra.userdata1 = &adapter;
    wgpuInstanceRequestAdapter(instance, options, ra);
    while (!adapter) wgpuInstanceProcessEvents(instance);
    return adapter;
}

static WGPUDevice request_device(WGPUInstance instance, WGPUAdapter adapter, bool timestamps) {
    WGPUDevice device = NULL;
    WGPUDeviceDescriptor desc = WGPU_DEVICE_DESCRIPTOR_INIT;
    WGPUFeatureName features[3];
    if (timestamps) features[desc.requiredFeatureCount++] = WGPUFeatureName_TimestampQuery;
    if (wgpuAdapterHasFeature(adapter, WGPUFeatureName_RG11B10UfloatRenderable))
        features[desc.requiredFeatureCount++] = WGPUFeatureName_RG11B10UfloatRenderable;
    if (wgpuAdapterHasFeature(adapter, WGPUFeatureName_DepthClipControl))
        features[desc.requiredFeatureCount++] = WGPUFeatureName_DepthClipControl;
    if (desc.requiredFeatureCount) desc.requiredFeatures = features;
    desc.uncapturedErrorCallbackInfo.callback = device_error;
    WGPURequestDeviceCallbackInfo rd = WGPU_REQUEST_DEVICE_CALLBACK_INFO_INIT;
    rd.mode = WGPUCallbackMode_AllowProcessEvents;
    rd.callback = device_ready;
    rd.userdata1 = &device;
    wgpuAdapterRequestDevice(adapter, &desc, rd);
    while (!device) wgpuInstanceProcessEvents(instance);
    return device;
}
