// SPDX-License-Identifier: MIT OR Apache-2.0
// Reusable wgpu-native GPU device, encoder, readback, and 4-slot async timing host.
#include "gpu_host.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum {
    TIMING_IDLE = 0,
    TIMING_RUNNING = 1,
    TIMING_RESOLVABLE = 2,
    TIMING_MAPPING = 3,
    TIMING_READABLE = 4,
    TIMING_FAILED = 5,
};

static void host_report(SglGpuHost *host, const char *op, int code, WGPUStringView msg) {
    if (host) atomic_store(&host->failed, true);
    fprintf(stderr, "sgl.host %s (%d): %.*s\n", op, code, (int)msg.length, msg.data ? msg.data : "");
}

typedef struct {
    SglGpuHost *host;
    WGPUAdapter adapter;
    bool done;
} AdapterReq;

typedef struct {
    SglGpuHost *host;
    WGPUDevice device;
    bool done;
} DeviceReq;

static void adapter_ready(WGPURequestAdapterStatus status, WGPUAdapter adapter, WGPUStringView msg,
                          void *userdata1, void *userdata2) {
    (void)userdata2;
    AdapterReq *req = userdata1;
    if (status != WGPURequestAdapterStatus_Success) host_report(req->host, "adapter", status, msg);
    req->adapter = adapter;
    req->done = true;
}

static void device_ready(WGPURequestDeviceStatus status, WGPUDevice device, WGPUStringView msg,
                         void *userdata1, void *userdata2) {
    (void)userdata2;
    DeviceReq *req = userdata1;
    if (status != WGPURequestDeviceStatus_Success) host_report(req->host, "device", status, msg);
    req->device = device;
    req->done = true;
}

static void device_error(WGPUDevice const *device, WGPUErrorType type, WGPUStringView msg,
                         void *userdata1, void *userdata2) {
    (void)device; (void)userdata2;
    host_report((SglGpuHost *)userdata1, "WebGPU error", type, msg);
}

static void device_lost(WGPUDevice const *device, WGPUDeviceLostReason reason, WGPUStringView msg,
                        void *userdata1, void *userdata2) {
    (void)device; (void)userdata2;
    if (reason != WGPUDeviceLostReason_Destroyed)
        host_report((SglGpuHost *)userdata1, "WebGPU device lost", reason, msg);
}

WGPUSurface sgl_host_create_metal_surface(WGPUInstance instance, void *layer) {
    WGPUSurfaceSourceMetalLayer source = WGPU_SURFACE_SOURCE_METAL_LAYER_INIT;
    source.layer = layer;
    WGPUSurfaceDescriptor desc = WGPU_SURFACE_DESCRIPTOR_INIT;
    desc.nextInChain = &source.chain;
    return wgpuInstanceCreateSurface(instance, &desc);
}

SglGpuHost *sgl_host_gpu_open_internal(void *metal_layer) {
    SglGpuHost *host = calloc(1, sizeof *host);
    if (!host) return NULL;
    atomic_init(&host->failed, false);

    host->instance = wgpuCreateInstance(NULL);
    if (!host->instance) {
        fputs("sgl.host: cannot create WebGPU instance\n", stderr);
        goto fail;
    }
    if (metal_layer) {
        host->surface = sgl_host_create_metal_surface(host->instance, metal_layer);
        if (!host->surface) {
            fputs("sgl.host: cannot create Metal surface\n", stderr);
            goto fail;
        }
    }

    WGPURequestAdapterOptions options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    options.backendType = WGPUBackendType_Metal;
    options.compatibleSurface = host->surface;
    AdapterReq areq = {.host = host};
    WGPURequestAdapterCallbackInfo ra = WGPU_REQUEST_ADAPTER_CALLBACK_INFO_INIT;
    ra.mode = WGPUCallbackMode_AllowProcessEvents;
    ra.callback = adapter_ready;
    ra.userdata1 = &areq;
    wgpuInstanceRequestAdapter(host->instance, &options, ra);
    while (!areq.done) wgpuInstanceProcessEvents(host->instance);
    host->adapter = areq.adapter;
    if (!host->adapter || atomic_load(&host->failed)) goto fail;

    WGPULimits limits = WGPU_LIMITS_INIT;
    WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
    if (wgpuAdapterGetInfo(host->adapter, &info) != WGPUStatus_Success) {
        fputs("sgl.host: adapter info unavailable\n", stderr);
        goto fail;
    }
    bool ok_limits = wgpuAdapterGetLimits(host->adapter, &limits) == WGPUStatus_Success;
    wgpuAdapterInfoFreeMembers(info);
    if (!ok_limits) {
        fputs("sgl.host: adapter limits unavailable\n", stderr);
        goto fail;
    }
    host->max_texture_2d = limits.maxTextureDimension2D;

    const WGPUFeatureName optional[] = {
        WGPUFeatureName_DepthClipControl,
        WGPUFeatureName_Depth32FloatStencil8,
        WGPUFeatureName_TextureCompressionBC,
        WGPUFeatureName_TextureCompressionETC2,
        WGPUFeatureName_TextureCompressionASTC,
        WGPUFeatureName_TimestampQuery,
        WGPUFeatureName_IndirectFirstInstance,
        WGPUFeatureName_ShaderF16,
        WGPUFeatureName_RG11B10UfloatRenderable,
        WGPUFeatureName_BGRA8UnormStorage,
        WGPUFeatureName_Float32Filterable,
        (WGPUFeatureName)WGPUNativeFeature_TextureAdapterSpecificFormatFeatures,
    };
    WGPUFeatureName features[sizeof optional / sizeof *optional];
    WGPUDeviceDescriptor desc = WGPU_DEVICE_DESCRIPTOR_INIT;
    for (size_t i = 0; i < sizeof optional / sizeof *optional; ++i) {
        if (wgpuAdapterHasFeature(host->adapter, optional[i]))
            features[desc.requiredFeatureCount++] = optional[i];
    }
    desc.requiredFeatures = features;
    desc.requiredLimits = &limits;
    desc.deviceLostCallbackInfo.mode = WGPUCallbackMode_AllowSpontaneous;
    desc.deviceLostCallbackInfo.callback = device_lost;
    desc.deviceLostCallbackInfo.userdata1 = host;
    desc.uncapturedErrorCallbackInfo.callback = device_error;
    desc.uncapturedErrorCallbackInfo.userdata1 = host;

    DeviceReq dreq = {.host = host};
    WGPURequestDeviceCallbackInfo rd = WGPU_REQUEST_DEVICE_CALLBACK_INFO_INIT;
    rd.mode = WGPUCallbackMode_AllowProcessEvents;
    rd.callback = device_ready;
    rd.userdata1 = &dreq;
    wgpuAdapterRequestDevice(host->adapter, &desc, rd);
    while (!dreq.done) wgpuInstanceProcessEvents(host->instance);
    host->device = dreq.device;
    if (!host->device || atomic_load(&host->failed)) goto fail;

    host->queue = wgpuDeviceGetQueue(host->device);
    if (!host->queue || atomic_load(&host->failed)) {
        fputs("sgl.host: cannot acquire queue\n", stderr);
        goto fail;
    }
    host->has_timestamps = wgpuDeviceHasFeature(host->device, WGPUFeatureName_TimestampQuery);
    host->timestamp_period = host->has_timestamps ? wgpuQueueGetTimestampPeriod(host->queue) : 0.0f;
    return host;

fail:
    sgl_host_gpu_close_internal(host);
    return NULL;
}

static void release_timings(SglGpuHost *host) {
    for (uint32_t i = 0; i < SGL_HOST_TIMING_SLOTS; ++i) {
        SglHostTimingSlot *t = &host->timings[i];
        if (t->readback) wgpuBufferRelease(t->readback);
        if (t->resolve) wgpuBufferRelease(t->resolve);
        if (t->query) wgpuQuerySetRelease(t->query);
        *t = (SglHostTimingSlot){0};
    }
    host->timing_first = 0;
    host->timing_busy = 0;
    host->timing_capacity = 0;
}

void sgl_host_gpu_close_internal(SglGpuHost *host) {
    if (!host) return;
    if (host->device) wgpuDevicePoll(host->device, WGPU_TRUE, NULL);
    release_timings(host);
    if (host->surface) wgpuSurfaceRelease(host->surface);
    if (host->queue) wgpuQueueRelease(host->queue);
    if (host->device) wgpuDeviceRelease(host->device);
    if (host->adapter) wgpuAdapterRelease(host->adapter);
    if (host->instance) wgpuInstanceRelease(host->instance);
    free(host);
}

uint64_t sgl_host_gpu_open_headless(void) {
    return SGL_HOST_HANDLE(sgl_host_gpu_open_internal(NULL));
}
void sgl_host_gpu_close(uint64_t h) { sgl_host_gpu_close_internal((SglGpuHost *)h); }
uint64_t sgl_host_gpu_device(uint64_t h) { return h ? SGL_HOST_HANDLE(((SglGpuHost *)h)->device) : 0; }
uint64_t sgl_host_gpu_queue(uint64_t h) { return h ? SGL_HOST_HANDLE(((SglGpuHost *)h)->queue) : 0; }
int32_t sgl_host_gpu_error(uint64_t h) { return h ? (int32_t)atomic_load(&((SglGpuHost *)h)->failed) : 1; }
void sgl_host_gpu_clear_error(uint64_t h) { if (h) atomic_store(&((SglGpuHost *)h)->failed, false); }
int32_t sgl_host_gpu_has_timestamps(uint64_t h) { return h ? (int32_t)((SglGpuHost *)h)->has_timestamps : 0; }
float sgl_host_gpu_timestamp_period(uint64_t h) { return h ? ((SglGpuHost *)h)->timestamp_period : 0.0f; }
uint32_t sgl_host_gpu_max_texture_2d(uint64_t h) { return h ? ((SglGpuHost *)h)->max_texture_2d : 0; }

void sgl_host_gpu_poll(uint64_t h, int32_t wait) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (host && host->device) wgpuDevicePoll(host->device, wait ? WGPU_TRUE : WGPU_FALSE, NULL);
}

uint64_t sgl_host_encoder_new(uint64_t h) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!host || !host->device) return 0;
    return SGL_HOST_HANDLE(wgpuDeviceCreateCommandEncoder(host->device, NULL));
}

void sgl_host_encoder_drop(uint64_t encoder) {
    if (encoder) wgpuCommandEncoderRelease((WGPUCommandEncoder)encoder);
}

int32_t sgl_host_encoder_submit(uint64_t h, uint64_t encoder) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!encoder) return 0;
    WGPUCommandBuffer cmd = NULL;
    if (host && host->queue && !atomic_load(&host->failed))
        cmd = wgpuCommandEncoderFinish((WGPUCommandEncoder)encoder, NULL);
    bool submit = cmd && host && host->queue && !atomic_load(&host->failed);
    if (submit) wgpuQueueSubmit(host->queue, 1, &cmd);
    if (cmd) wgpuCommandBufferRelease(cmd);
    sgl_host_encoder_drop(encoder);
    return submit ? 1 : 0;
}

typedef struct {
    SglGpuHost *host;
    bool ok;
} MapReq;

static void buffer_mapped(WGPUMapAsyncStatus status, WGPUStringView msg, void *userdata1, void *userdata2) {
    (void)userdata2;
    MapReq *req = userdata1;
    if (status != WGPUMapAsyncStatus_Success) host_report(req->host, "readback", status, msg);
    req->ok = status == WGPUMapAsyncStatus_Success;
}

int32_t sgl_host_read_buffer(uint64_t h, uint64_t buffer, uint64_t size, uint8_t *dst, size_t length) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!host || !host->device || !buffer || !dst || !size || length < size) return 0;
    MapReq req = {.host = host, .ok = false};
    WGPUBufferMapCallbackInfo cb = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
    cb.mode = WGPUCallbackMode_AllowProcessEvents;
    cb.callback = buffer_mapped;
    cb.userdata1 = &req;
    wgpuBufferMapAsync((WGPUBuffer)buffer, WGPUMapMode_Read, 0, size, cb);
    wgpuDevicePoll(host->device, WGPU_TRUE, NULL);
    if (!req.ok) return 0;
    const void *src = wgpuBufferGetConstMappedRange((WGPUBuffer)buffer, 0, size);
    if (src) memcpy(dst, src, (size_t)size);
    wgpuBufferUnmap((WGPUBuffer)buffer);
    return (src && !atomic_load(&host->failed)) ? 1 : 0;
}

uint64_t sgl_host_now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC);
}

// 4-slot async GPU timestamp ring (matches SGL3D src/timing.rs).
static void timing_work_done(WGPUQueueWorkDoneStatus status, WGPUStringView msg, void *userdata1, void *userdata2) {
    SglHostTimingSlot *slot = userdata1;
    SglGpuHost *host = userdata2;
    if (status != WGPUQueueWorkDoneStatus_Success) host_report(host, "timestamp submit", status, msg);
    slot->state = status == WGPUQueueWorkDoneStatus_Success ? TIMING_RESOLVABLE : TIMING_FAILED;
}

static void timing_mapped(WGPUMapAsyncStatus status, WGPUStringView msg, void *userdata1, void *userdata2) {
    SglHostTimingSlot *slot = userdata1;
    SglGpuHost *host = userdata2;
    if (status != WGPUMapAsyncStatus_Success)
        host_report(host, "timestamp readback", status, msg);
    slot->state = status == WGPUMapAsyncStatus_Success ? TIMING_READABLE : TIMING_FAILED;
}

int32_t sgl_host_timing_init(uint64_t h, uint32_t query_capacity) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!host || !host->device || !host->has_timestamps || !query_capacity) return 0;
    release_timings(host);
    size_t bytes = (size_t)query_capacity * sizeof(uint64_t);
    for (uint32_t i = 0; i < SGL_HOST_TIMING_SLOTS; ++i) {
        SglHostTimingSlot *t = &host->timings[i];
        WGPUQuerySetDescriptor qd = WGPU_QUERY_SET_DESCRIPTOR_INIT;
        qd.type = WGPUQueryType_Timestamp;
        qd.count = query_capacity;
        t->query = wgpuDeviceCreateQuerySet(host->device, &qd);
        WGPUBufferDescriptor bd = WGPU_BUFFER_DESCRIPTOR_INIT;
        bd.size = bytes;
        bd.usage = WGPUBufferUsage_QueryResolve | WGPUBufferUsage_CopySrc;
        t->resolve = wgpuDeviceCreateBuffer(host->device, &bd);
        bd.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
        t->readback = wgpuDeviceCreateBuffer(host->device, &bd);
        t->capacity = query_capacity;
        t->state = TIMING_IDLE;
        if (!t->query || !t->resolve || !t->readback || atomic_load(&host->failed)) {
            release_timings(host);
            return 0;
        }
    }
    host->timing_capacity = query_capacity;
    return 1;
}

int32_t sgl_host_timing_poll(uint64_t h) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!host || !host->device) return 0;
    wgpuDevicePoll(host->device, WGPU_FALSE, NULL);
    if (atomic_load(&host->failed)) return 0;
    for (uint32_t i = 0; i < host->timing_busy; ++i) {
        SglHostTimingSlot *t = &host->timings[(host->timing_first + i) % SGL_HOST_TIMING_SLOTS];
        if (t->state == TIMING_FAILED) return 0;
        if (t->state != TIMING_RESOLVABLE) continue;
        WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(host->device, NULL);
        if (!enc) return 0;
        size_t bytes = (size_t)t->count * sizeof(uint64_t);
        wgpuCommandEncoderResolveQuerySet(enc, t->query, 0, t->count, t->resolve, 0);
        wgpuCommandEncoderCopyBufferToBuffer(enc, t->resolve, 0, t->readback, 0, bytes);
        int32_t submitted = sgl_host_encoder_submit(h, SGL_HOST_HANDLE(enc));
        if (!submitted || atomic_load(&host->failed)) return 0;
        WGPUBufferMapCallbackInfo cb = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
        cb.mode = WGPUCallbackMode_AllowProcessEvents;
        cb.callback = timing_mapped;
        cb.userdata1 = t;
        cb.userdata2 = host;
        t->state = TIMING_MAPPING;
        wgpuBufferMapAsync(t->readback, WGPUMapMode_Read, 0, bytes, cb);
    }
    return atomic_load(&host->failed) ? 0 : 1;
}

uint64_t sgl_host_timing_acquire(uint64_t h, uint32_t *out_slot) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!host || !host->timing_capacity || host->timing_busy >= SGL_HOST_TIMING_SLOTS) return 0;
    uint32_t slot = (host->timing_first + host->timing_busy) % SGL_HOST_TIMING_SLOTS;
    if (out_slot) *out_slot = slot;
    return SGL_HOST_HANDLE(host->timings[slot].query);
}

void sgl_host_timing_mark_submitted(uint64_t h, uint32_t slot, uint32_t count) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!host || slot >= SGL_HOST_TIMING_SLOTS || !count || count > host->timing_capacity) return;
    SglHostTimingSlot *t = &host->timings[slot];
    t->count = count;
    t->state = TIMING_RUNNING;
    host->timing_busy++;
    WGPUQueueWorkDoneCallbackInfo done = WGPU_QUEUE_WORK_DONE_CALLBACK_INFO_INIT;
    done.mode = WGPUCallbackMode_AllowProcessEvents;
    done.callback = timing_work_done;
    done.userdata1 = t;
    done.userdata2 = host;
    wgpuQueueOnSubmittedWorkDone(host->queue, done);
}

uint32_t sgl_host_timing_read(uint64_t h, uint32_t *out_slot, uint64_t *out_ticks, size_t max_ticks) {
    SglGpuHost *host = (SglGpuHost *)h;
    if (!host || !host->timing_busy) return 0;
    SglHostTimingSlot *t = &host->timings[host->timing_first];
    if (t->state != TIMING_READABLE) return 0;
    uint32_t count = t->count;
    const uint64_t *mapped = wgpuBufferGetConstMappedRange(t->readback, 0, (size_t)count * sizeof(uint64_t));
    uint32_t copied = 0;
    if (mapped && out_ticks && max_ticks >= count) {
        memcpy(out_ticks, mapped, (size_t)count * sizeof(uint64_t));
        copied = count;
    }
    wgpuBufferUnmap(t->readback);
    if (out_slot) *out_slot = host->timing_first;
    t->state = TIMING_IDLE;
    t->count = 0;
    host->timing_first = (host->timing_first + 1) % SGL_HOST_TIMING_SLOTS;
    host->timing_busy--;
    return copied;
}

uint32_t sgl_host_timing_busy(uint64_t h) {
    return h ? ((SglGpuHost *)h)->timing_busy : 0;
}
