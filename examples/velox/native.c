// SPDX-License-Identifier: MIT OR Apache-2.0
// Game-side offscreen host. Velox only records passes into the supplied encoder.
#include "host.h"

enum { WIDTH = 256, HEIGHT = 192, ROW = WIDTH * 4, SIZE = ROW * HEIGHT };

static void render(uint64_t host, uint64_t queue, uint64_t renderer,
                   uint64_t texture, uint64_t view, uint64_t readback,
                   uint32_t mode, const char *path) {
    uint64_t encoder = sgl_host_encoder_new(host);
    if (!encoder) {
        fputs("GPU encoder allocation failed\n", stderr);
        exit(1);
    }
    check_blood("demo_frame", demo_frame(renderer, queue, encoder, view, mode));
    // 256-pixel width already satisfies WebGPU/Metal row alignment.
    sgl_copy_texture_to_buffer(encoder, texture, 0, 0, 0, 0, WIDTH, HEIGHT,
                               readback, 0, ROW, HEIGHT);
    if (!sgl_host_encoder_submit(host, encoder)) {
        fputs("GPU submit failed\n", stderr);
        exit(1);
    }

    static uint8_t pixels[SIZE];
    if (!sgl_host_read_buffer(host, readback, SIZE, pixels, SIZE)) {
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
}

int main(int argc, char **argv) {
    if (argc > 3) {
        fprintf(stderr, "usage: %s [card.rgba [sky.rgba]]\n", argv[0]);
        return 2;
    }
    if (blood_thread_enter() != 0) return 1;
    uint64_t host = sgl_host_gpu_open_headless();
    if (!host) {
        fputs("Headless GPU host unavailable\n", stderr);
        blood_thread_leave();
        return 1;
    }
    uint64_t device = sgl_host_gpu_device(host);
    uint64_t queue = sgl_host_gpu_queue(host);

    uint64_t base = solid(device, queue, SGL_FMT_RGBA8_SRGB, (uint8_t[]){224, 36, 20, 255});
    uint64_t normal = solid(device, queue, SGL_FMT_RGBA8, (uint8_t[]){128, 128, 255, 255});
    uint64_t orm = solid(device, queue, SGL_FMT_RGBA8, (uint8_t[]){255, 235, 0, 255});
    uint64_t renderer = demo_create(device, queue, base, normal, orm, WIDTH, HEIGHT);
    check_blood("demo_create", renderer);
    sgl_release(SGL_KIND_VIEW, base);
    sgl_release(SGL_KIND_VIEW, normal);
    sgl_release(SGL_KIND_VIEW, orm);

    uint64_t texture = sgl_texture(device, WIDTH, HEIGHT, 1, SGL_FMT_RGBA8, 1,
                                   SGL_TEX_RENDER_ATTACHMENT | SGL_TEX_COPY_SRC);
    uint64_t view = sgl_view(texture, 0, 1);
    uint64_t readback = sgl_buffer(device, SIZE, SGL_BUF_MAP_READ | SGL_BUF_COPY_DST);
    if (!texture || !view || !readback) {
        fputs("Target or readback allocation failed\n", stderr);
        exit(1);
    }

    render(host, queue, renderer, texture, view, readback, 0, argc > 1 ? argv[1] : NULL);
    render(host, queue, renderer, texture, view, readback, 3, NULL);
    render(host, queue, renderer, texture, view, readback, 1, argc > 2 ? argv[2] : NULL);
    demo_drop(renderer);
    check_blood("demo_drop", 1);
    sgl_release(SGL_KIND_BUFFER, readback);
    sgl_release(SGL_KIND_VIEW, view);
    sgl_release(SGL_KIND_TEXTURE, texture);
    if (sgl_host_gpu_error(host)) {
        fputs("GPU error recorded during offscreen render\n", stderr);
        sgl_host_gpu_close(host);
        blood_thread_leave();
        return 1;
    }
    sgl_host_gpu_close(host);
    blood_thread_leave();
    return 0;
}
