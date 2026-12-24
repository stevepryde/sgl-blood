// SPDX-License-Identifier: MIT OR Apache-2.0
// Offscreen Thalassa benchmark. Keep the samples and timing boundaries in sync
// with the Rust example's run_bench and render_frame.
#include "assets.h"
#include <math.h>
#include <time.h>

static const float times[] = {0, 12, 19, 24.5, 28.5, 43};
static const WGPUExtent3D sizes[] = {{1920, 1080, 1}, {1280, 720, 1}};
enum { STAMP_BYTES = 2 * sizeof(uint64_t), PIXEL_OFFSET = 256 };

typedef struct {
    WGPUDevice device;
    WGPUQueue queue;
    uint64_t renderer;
    WGPUQuerySet queries;
    WGPUBuffer resolve;
    WGPUTexture texture;
    WGPUTextureView view;
    WGPUBuffer readback;
    WGPUExtent3D size;
} Host;

typedef struct {
    double wall_ms, gpu_ms, encode_ms;
} Timing;

static uint64_t now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static WGPUBuffer buffer(WGPUDevice device, WGPUBufferUsage usage, size_t size) {
    WGPUBufferDescriptor desc = WGPU_BUFFER_DESCRIPTOR_INIT;
    desc.usage = usage;
    desc.size = size;
    return wgpuDeviceCreateBuffer(device, &desc);
}

static void release_target(Host *host) {
    wgpuBufferRelease(host->readback);
    wgpuTextureViewRelease(host->view);
    wgpuTextureRelease(host->texture);
}

static void set_target(Host *host, WGPUExtent3D size) {
    if (host->texture) {
        check_blood("demo_window_resize", demo_window_resize(host->renderer, size.width, size.height));
        release_target(host);
    }
    WGPUTextureDescriptor desc = WGPU_TEXTURE_DESCRIPTOR_INIT;
    desc.format = WGPUTextureFormat_BGRA8Unorm;
    desc.size = size;
    desc.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
    host->size = size;
    host->texture = wgpuDeviceCreateTexture(host->device, &desc);
    host->view = wgpuTextureCreateView(host->texture, NULL);
    host->readback = buffer(host->device, WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead,
                            PIXEL_OFFSET + size.width * size.height * 4);
}

static void submit(WGPUQueue queue, WGPUCommandEncoder encoder) {
    WGPUCommandBuffer commands = wgpuCommandEncoderFinish(encoder, NULL);
    wgpuQueueSubmit(queue, 1, &commands);
    wgpuCommandBufferRelease(commands);
    wgpuCommandEncoderRelease(encoder);
}

static void mapped(WGPUMapAsyncStatus status, WGPUStringView message, void *result, void *unused) {
    (void)unused;
    if (status != WGPUMapAsyncStatus_Success) fail_gpu("readback", message);
    *(bool *)result = true;
}

static Timing render_frame(Host *host, float seconds, NSURL *capture) {
    uint64_t begin = now_ns();
    WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(host->device, NULL);
    uint32_t ok = demo_window_frame(host->renderer, HANDLE(host->queue), HANDLE(encoder),
                                    HANDLE(host->view), seconds, 0, 0, HANDLE(host->queries));
    double encode_ms = (now_ns() - begin) / 1e6;
    check_blood("demo_window_frame", ok);

    // Metal publishes the fragment-end timestamp when the first submission completes.
    submit(host->queue, encoder);
    wgpuDevicePoll(host->device, WGPU_TRUE, NULL);
    encoder = wgpuDeviceCreateCommandEncoder(host->device, NULL);
    wgpuCommandEncoderResolveQuerySet(encoder, host->queries, 0, 2, host->resolve, 0);
    wgpuCommandEncoderCopyBufferToBuffer(encoder, host->resolve, 0, host->readback, 0, STAMP_BYTES);
    size_t bytes = STAMP_BYTES;
    if (capture) {
        WGPUTexelCopyTextureInfo src = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
        src.texture = host->texture;
        WGPUTexelCopyBufferInfo dst = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
        dst.buffer = host->readback;
        dst.layout.offset = PIXEL_OFFSET;
        dst.layout.bytesPerRow = host->size.width * 4; // Both widths give 256-byte aligned rows.
        wgpuCommandEncoderCopyTextureToBuffer(encoder, &src, &dst, &host->size);
        bytes = PIXEL_OFFSET + dst.layout.bytesPerRow * host->size.height;
    }
    submit(host->queue, encoder);

    bool ready = false;
    WGPUBufferMapCallbackInfo map = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
    map.mode = WGPUCallbackMode_AllowProcessEvents;
    map.callback = mapped;
    map.userdata1 = &ready;
    wgpuBufferMapAsync(host->readback, WGPUMapMode_Read, 0, bytes, map);
    wgpuDevicePoll(host->device, WGPU_TRUE, NULL);
    const uint64_t *ticks = ready ? wgpuBufferGetConstMappedRange(host->readback, 0, bytes) : NULL;
    if (!ticks || !ticks[0] || ticks[1] <= ticks[0] || ticks[1] == UINT64_MAX) {
        fprintf(stderr, "Invalid GPU timestamps at %g s\n", seconds);
        exit(1);
    }
    uint64_t elapsed = ticks[1] - ticks[0];
    if (capture) {
        const char *path = capture.fileSystemRepresentation;
        FILE *out = fopen(path, "wb");
        if (!out || fwrite((const uint8_t *)ticks + PIXEL_OFFSET, 1, bytes - PIXEL_OFFSET, out)
                        != bytes - PIXEL_OFFSET || fclose(out)) {
            perror(path);
            exit(1);
        }
    }
    wgpuBufferUnmap(host->readback);
    double gpu_ms = elapsed * (double)wgpuQueueGetTimestampPeriod(host->queue) / 1e6;
    return (Timing){(now_ns() - begin) / 1e6, gpu_ms, encode_ms};
}

static void run_bench(Host *host, NSURL *out) {
    NSURL *path = [out URLByAppendingPathComponent:@"bench.csv"];
    FILE *csv = fopen(path.fileSystemRepresentation, "w");
    if (!csv || fprintf(csv, "width,height,seconds,sample,wall_ms,gpu_ms,encode_ms\n") < 0) {
        perror(path.fileSystemRepresentation);
        exit(1);
    }
    for (size_t i = 0; i < sizeof sizes / sizeof *sizes; ++i) {
        if (i) set_target(host, sizes[i]);
        for (size_t j = 0; j < sizeof times / sizeof *times; ++j) {
            render_frame(host, times[j], nil);
            for (int sample = 0; sample < 12; ++sample) {
                Timing t = render_frame(host, times[j], nil);
                if (fprintf(csv, "%u,%u,%g,%d,%.6f,%.6f,%.6f\n", host->size.width, host->size.height,
                            times[j], sample, t.wall_ms, t.gpu_ms, t.encode_ms) < 0) {
                    perror(path.fileSystemRepresentation);
                    exit(1);
                }
            }
        }
    }
    if (fclose(csv)) {
        perror(path.fileSystemRepresentation);
        exit(1);
    }

    set_target(host, sizes[0]);
    for (size_t j = 0; j < sizeof times / sizeof *times; ++j) {
        NSString *name = [NSString stringWithFormat:@"t%g.bgra", times[j]];
        render_frame(host, times[j], [out URLByAppendingPathComponent:name]);
    }
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s RESOURCES_DIR OUTPUT_DIRECTORY\n", argv[0]);
        return 2;
    }
    @autoreleasepool {
        NSURL *root = [NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
        NSURL *out = [NSURL fileURLWithPath:@(argv[2]) isDirectory:YES];
        uint64_t start = now_ns();
        if (blood_thread_enter() != 0) return 1;
        WGPUInstance instance = wgpuCreateInstance(NULL);
        WGPURequestAdapterOptions options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
        options.backendType = WGPUBackendType_Metal;
        WGPUAdapter adapter = request_adapter(instance, &options);
        if (!wgpuAdapterHasFeature(adapter, WGPUFeatureName_TimestampQuery)) {
            fputs("Benchmark requires GPU timestamp queries\n", stderr);
            return 1;
        }
        Host host = {0};
        host.device = request_device(instance, adapter, true);
        host.queue = wgpuDeviceGetQueue(host.device);
        double period = wgpuQueueGetTimestampPeriod(host.queue);
        WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
        if (wgpuAdapterGetInfo(adapter, &info) != WGPUStatus_Success || !isfinite(period) || period <= 0) {
            fputs("Metal adapter or GPU timestamp period unavailable\n", stderr);
            return 1;
        }
        fprintf(stderr, "Metal: %.*s, %g ns/tick\n", (int)info.device.length, info.device.data, period);
        wgpuAdapterInfoFreeMembers(info);
        @autoreleasepool {
            host.renderer = load_tour(host.device, host.queue, root, sizes[0].width, sizes[0].height);
        }
        set_target(&host, sizes[0]);
        WGPUQuerySetDescriptor queries = WGPU_QUERY_SET_DESCRIPTOR_INIT;
        queries.type = WGPUQueryType_Timestamp;
        queries.count = 2;
        host.queries = wgpuDeviceCreateQuerySet(host.device, &queries);
        host.resolve = buffer(host.device, WGPUBufferUsage_QueryResolve | WGPUBufferUsage_CopySrc, STAMP_BYTES);
        fprintf(stderr, "Setup %.3fs\n", (now_ns() - start) / 1e9);

        run_bench(&host, out);

        demo_window_drop(host.renderer);
        check_blood("demo_window_drop", 1);
        wgpuBufferRelease(host.resolve);
        wgpuQuerySetRelease(host.queries);
        release_target(&host);
        wgpuQueueRelease(host.queue);
        wgpuDeviceRelease(host.device);
        wgpuAdapterRelease(adapter);
        wgpuInstanceRelease(instance);
        blood_thread_leave();
    }
    return 0;
}
