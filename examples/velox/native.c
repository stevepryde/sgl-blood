// SPDX-License-Identifier: MIT OR Apache-2.0
// Game-side offscreen host. Velox only records passes into the supplied encoder.
#include <webgpu/wgpu.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "demo.h"

#define HANDLE(ptr) ((uint64_t)(uintptr_t)(ptr))

enum { WIDTH = 256, HEIGHT = 192, ROW = WIDTH * 4, SIZE = ROW * HEIGHT };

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

static void mapped(WGPUMapAsyncStatus status, WGPUStringView message, void *result, void *unused) {
    (void)unused;
    if (status != WGPUMapAsyncStatus_Success) fail_gpu("readback", message);
    *(int *)result = 1;
}

static WGPUTextureView solid(WGPUDevice device, WGPUQueue queue,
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

static void render(WGPUDevice device, WGPUQueue queue, uint64_t renderer,
                   WGPUTexture texture, WGPUTextureView view, WGPUBuffer readback,
                   uint32_t mode, const char *path) {
    WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(device, NULL);
    check_blood("demo_frame", demo_frame(renderer, HANDLE(queue), HANDLE(encoder), HANDLE(view), mode));
    WGPUTexelCopyTextureInfo src = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    src.texture = texture;
    WGPUTexelCopyBufferInfo dst = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
    dst.buffer = readback;
    dst.layout.bytesPerRow = ROW; // 256-pixel width already satisfies WebGPU row alignment.
    WGPUExtent3D size = {WIDTH, HEIGHT, 1};
    wgpuCommandEncoderCopyTextureToBuffer(encoder, &src, &dst, &size);
    WGPUCommandBuffer commands = wgpuCommandEncoderFinish(encoder, NULL);
    wgpuQueueSubmit(queue, 1, &commands);
    wgpuCommandBufferRelease(commands);
    wgpuCommandEncoderRelease(encoder);

    int ready = 0;
    WGPUBufferMapCallbackInfo map = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
    map.mode = WGPUCallbackMode_AllowProcessEvents;
    map.callback = mapped;
    map.userdata1 = &ready;
    wgpuBufferMapAsync(readback, WGPUMapMode_Read, 0, SIZE, map);
    wgpuDevicePoll(device, WGPU_TRUE, NULL);
    const uint8_t *pixels = ready ? wgpuBufferGetConstMappedRange(readback, 0, SIZE) : NULL;
    if (!pixels) {
        fputs("GPU readback unavailable\n", stderr);
        exit(1);
    }
    const uint8_t *center = pixels + ((HEIGHT / 2) * WIDTH + WIDTH / 2) * 4;
    int moved = mode == 1;
    printf("%s center RGB %u %u %u\n", moved ? "sky" : "card", center[0], center[1], center[2]);
    if (moved ? center[0] >= center[2] : center[0] <= center[2]) {
        fputs("Expected the red foreground to move away and reveal the sky\n", stderr);
        exit(1);
    }
    if (path) {
        FILE *out = fopen(path, "wb");
        if (!out || fwrite(pixels, 1, SIZE, out) != SIZE || fclose(out)) {
            perror(path);
            exit(1);
        }
    }
    wgpuBufferUnmap(readback);
}

int main(int argc, char **argv) {
    if (argc > 3) {
        fprintf(stderr, "usage: %s [card.rgba [sky.rgba]]\n", argv[0]);
        return 2;
    }
    if (blood_thread_enter() != 0) return 1;
    WGPUInstance instance = wgpuCreateInstance(NULL);
    WGPUAdapter adapter = NULL;
    WGPURequestAdapterCallbackInfo ra = WGPU_REQUEST_ADAPTER_CALLBACK_INFO_INIT;
    ra.mode = WGPUCallbackMode_AllowProcessEvents;
    ra.callback = adapter_ready;
    ra.userdata1 = &adapter;
    wgpuInstanceRequestAdapter(instance, NULL, ra);
    while (!adapter) wgpuInstanceProcessEvents(instance);

    WGPUDevice device = NULL;
    WGPUDeviceDescriptor desc = WGPU_DEVICE_DESCRIPTOR_INIT;
    desc.uncapturedErrorCallbackInfo.callback = device_error;
    WGPURequestDeviceCallbackInfo rd = WGPU_REQUEST_DEVICE_CALLBACK_INFO_INIT;
    rd.mode = WGPUCallbackMode_AllowProcessEvents;
    rd.callback = device_ready;
    rd.userdata1 = &device;
    wgpuAdapterRequestDevice(adapter, &desc, rd);
    while (!device) wgpuInstanceProcessEvents(instance);
    WGPUQueue queue = wgpuDeviceGetQueue(device);

    WGPUTextureView base = solid(device, queue, WGPUTextureFormat_RGBA8UnormSrgb, (uint8_t[]){224, 36, 20, 255});
    WGPUTextureView normal = solid(device, queue, WGPUTextureFormat_RGBA8Unorm, (uint8_t[]){128, 128, 255, 255});
    WGPUTextureView orm = solid(device, queue, WGPUTextureFormat_RGBA8Unorm, (uint8_t[]){255, 235, 0, 255});
    uint64_t renderer = demo_create(HANDLE(device), HANDLE(queue), HANDLE(base), HANDLE(normal), HANDLE(orm), WIDTH, HEIGHT);
    check_blood("demo_create", renderer);
    wgpuTextureViewRelease(base);
    wgpuTextureViewRelease(normal);
    wgpuTextureViewRelease(orm);

    WGPUTextureDescriptor target = WGPU_TEXTURE_DESCRIPTOR_INIT;
    target.size = (WGPUExtent3D){WIDTH, HEIGHT, 1};
    target.format = WGPUTextureFormat_RGBA8Unorm;
    target.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
    WGPUTexture texture = wgpuDeviceCreateTexture(device, &target);
    WGPUTextureView view = wgpuTextureCreateView(texture, NULL);
    WGPUBufferDescriptor buffer = WGPU_BUFFER_DESCRIPTOR_INIT;
    buffer.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
    buffer.size = SIZE;
    WGPUBuffer readback = wgpuDeviceCreateBuffer(device, &buffer);

    render(device, queue, renderer, texture, view, readback, 0, argc > 1 ? argv[1] : NULL);
    render(device, queue, renderer, texture, view, readback, 3, NULL);
    render(device, queue, renderer, texture, view, readback, 1, argc > 2 ? argv[2] : NULL);
    demo_drop(renderer);
    check_blood("demo_drop", 1);
    wgpuBufferRelease(readback);
    wgpuTextureViewRelease(view);
    wgpuTextureRelease(texture);
    wgpuQueueRelease(queue);
    wgpuDeviceRelease(device);
    wgpuAdapterRelease(adapter);
    wgpuInstanceRelease(instance);
    blood_thread_leave();
    return 0;
}
