// SPDX-License-Identifier: MIT OR Apache-2.0
// Offscreen Thalassa benchmark. Keep the samples and timing boundaries in sync
// with the Rust example's run_bench and render_frame.
#include "assets.h"
#include <math.h>
#include <time.h>

typedef struct { uint32_t width, height; } Extent2D;

static const float times[] = {0, 12, 19, 24.5, 28.5, 43};
static const Extent2D sizes[] = {{1920, 1080}, {1280, 720}};

typedef struct {
    uint64_t host;
    uint64_t device;
    uint64_t queue;
    uint64_t renderer;
    uint64_t texture;
    uint64_t view;
    uint64_t readback;
    uint8_t *pixels;
    size_t pixels_cap;
    Extent2D size;
} Host;

typedef struct {
    double wall_ms, gpu_ms, encode_ms;
} Timing;

static uint64_t now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static void release_target(Host *host) {
    sgl_release(SGL_KIND_BUFFER, host->readback);
    sgl_release(SGL_KIND_VIEW, host->view);
    sgl_release(SGL_KIND_TEXTURE, host->texture);
    host->readback = host->view = host->texture = 0;
}

static void set_target(Host *host, Extent2D size) {
    if (host->texture) {
        check_blood("demo_window_resize", demo_window_resize(host->renderer, size.width, size.height));
        release_target(host);
    }
    host->size = size;
    host->texture = sgl_texture(host->device, size.width, size.height, 1, SGL_FMT_BGRA8, 1,
                                SGL_TEX_RENDER_ATTACHMENT | SGL_TEX_COPY_SRC);
    host->view = sgl_view(host->texture, 0, 1);
    size_t bytes = (size_t)size.width * size.height * 4;
    host->readback = sgl_buffer(host->device, bytes, SGL_BUF_MAP_READ | SGL_BUF_COPY_DST);
    if (!host->texture || !host->view || !host->readback) {
        fputs("Benchmark target allocation failed\n", stderr);
        exit(1);
    }
    if (bytes > host->pixels_cap) {
        free(host->pixels);
        host->pixels = malloc(bytes);
        if (!host->pixels) {
            fputs("Benchmark pixel buffer allocation failed\n", stderr);
            exit(1);
        }
        host->pixels_cap = bytes;
    }
}

static Timing render_frame(Host *host, float seconds, NSURL *capture) {
    uint32_t slot = 0;
    uint64_t queries = sgl_host_timing_acquire(host->host, &slot);
    if (!queries) {
        fputs("GPU timestamp slot unavailable\n", stderr);
        exit(1);
    }

    uint64_t begin = now_ns();
    uint64_t encoder = sgl_host_encoder_new(host->host);
    if (!encoder) {
        fputs("GPU encoder allocation failed\n", stderr);
        exit(1);
    }
    uint32_t ok = demo_window_frame(host->renderer, host->queue, encoder,
                                    host->view, seconds, 0, 0, queries);
    double encode_ms = (now_ns() - begin) / 1e6;
    check_blood("demo_window_frame", ok);

    size_t bytes = (size_t)host->size.width * host->size.height * 4;
    if (capture) {
        // Both widths (1920, 1280) give 256-byte aligned rows.
        sgl_copy_texture_to_buffer(encoder, host->texture, 0, 0, 0, 0,
                                   host->size.width, host->size.height,
                                   host->readback, 0, host->size.width * 4, host->size.height);
    }
    if (!sgl_host_encoder_submit(host->host, encoder)) {
        fputs("GPU submit failed\n", stderr);
        exit(1);
    }
    sgl_host_timing_mark_submitted(host->host, slot, 2);

    uint64_t ticks[2] = {0, 0};
    uint32_t read_count = 0;
    for (int attempt = 0; attempt < 4 && read_count == 0; ++attempt) {
        sgl_host_gpu_poll(host->host, 1);
        if (!sgl_host_timing_poll(host->host)) {
            fputs("GPU timing poll failed\n", stderr);
            exit(1);
        }
        uint32_t done_slot = 0;
        read_count = sgl_host_timing_read(host->host, &done_slot, ticks, 2);
    }
    if (read_count != 2 || !ticks[0] || ticks[1] <= ticks[0] || ticks[1] == UINT64_MAX) {
        fprintf(stderr, "Invalid GPU timestamps at %g s\n", seconds);
        exit(1);
    }
    uint64_t elapsed = ticks[1] - ticks[0];
    if (capture) {
        if (!sgl_host_read_buffer(host->host, host->readback, bytes, host->pixels, bytes)) {
            fputs("Benchmark pixel readback failed\n", stderr);
            exit(1);
        }
        const char *path = capture.fileSystemRepresentation;
        FILE *out = fopen(path, "wb");
        if (!out || fwrite(host->pixels, 1, bytes, out) != bytes || fclose(out)) {
            perror(path);
            exit(1);
        }
    }
    double gpu_ms = elapsed * (double)sgl_host_gpu_timestamp_period(host->host) / 1e6;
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
        Host host = {0};
        host.host = sgl_host_gpu_open_headless();
        if (!host.host) {
            fputs("Headless GPU host unavailable\n", stderr);
            blood_thread_leave();
            return 1;
        }
        if (!sgl_host_gpu_has_timestamps(host.host) || !sgl_host_timing_init(host.host, 2)) {
            fputs("Benchmark requires GPU timestamp queries\n", stderr);
            sgl_host_gpu_close(host.host);
            blood_thread_leave();
            return 1;
        }
        double period = sgl_host_gpu_timestamp_period(host.host);
        if (!isfinite(period) || period <= 0) {
            fputs("GPU timestamp period unavailable\n", stderr);
            sgl_host_gpu_close(host.host);
            blood_thread_leave();
            return 1;
        }
        host.device = sgl_host_gpu_device(host.host);
        host.queue = sgl_host_gpu_queue(host.host);
        fprintf(stderr, "Metal GPU timestamps: %g ns/tick\n", period);
        @autoreleasepool {
            host.renderer = load_tour(host.device, host.queue, root, sizes[0].width, sizes[0].height);
        }
        set_target(&host, sizes[0]);
        fprintf(stderr, "Setup %.3fs\n", (now_ns() - start) / 1e9);

        run_bench(&host, out);

        demo_window_drop(host.renderer);
        check_blood("demo_window_drop", 1);
        release_target(&host);
        free(host.pixels);
        sgl_host_gpu_close(host.host);
        blood_thread_leave();
    }
    return 0;
}
