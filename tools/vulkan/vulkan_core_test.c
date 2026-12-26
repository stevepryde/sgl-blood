// SPDX-License-Identifier: MIT OR Apache-2.0
// Headless Vulkan 1.3 core test suite (runs on Linux Lavapipe / HW GPU and Windows Vulkan).
#include "vk_internal.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../diagnostic_readback_test.h"

#define STR(s) (const uint8_t *)(s), sizeof(s) - 1
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static uint64_t host, device, queue;
enum { CopySrc = 4, CopyDst = 8, Vertex = 32, Uniform = 64, Storage = 128, Readback = 9, Target = 17 };

static void test_headless_frames(void) {
    uint64_t src = sgl_buffer(device, 4, CopySrc | CopyDst);
    uint64_t dst = sgl_buffer(device, 400, Readback);
    assert(src && dst);
    for (uint32_t i = 0; i < 100; ++i) {
        sgl_write(queue, src, (const uint8_t *)&i, sizeof(i));
        uint64_t enc = sgl_host_encoder_new(host);
        sgl_copy_buffer(enc, src, 0, dst, 4 * i, 4);
        assert(sgl_host_encoder_submit(host, enc));
        enc = sgl_host_encoder_new(host);
        sgl_clear_buffer(enc, dst, 0, 400);
        sgl_host_encoder_drop(enc);
    }
    uint32_t values[100];
    assert(sgl_host_read_buffer(host, dst, sizeof(values), (uint8_t *)values, sizeof(values)));
    for (unsigned i = 0; i < COUNT(values); ++i) assert(values[i] == i);
    sgl_release(1, src);
    sgl_release(1, dst);
    puts("PASS 100 headless frames + dropped encoders");
}

static void test_ordering(void) {
    uint64_t input = sgl_buffer(device, 16, CopySrc | CopyDst);
    uint64_t result = sgl_buffer(device, 32, Readback);
    const float data[][4] = {{1, 2, 3, 4}, {5, 6, 7, 8}};
    sgl_rows(queue, input, &data[0], 1);
    sgl_host_encoder_drop(sgl_host_encoder_new(host));
    uint64_t enc = sgl_host_encoder_new(host);
    sgl_copy_buffer(enc, input, 0, result, 0, 16);
    assert(sgl_host_encoder_submit(host, enc));
    assert(sgl_host_queue_track(host));

    enc = sgl_host_encoder_new(host);
    sgl_copy_buffer(enc, input, 0, result, 16, 16);
    sgl_rows(queue, input, &data[1], 1);
    assert(sgl_host_encoder_submit_tracked(host, enc));
    sgl_release(1, input);
    float out[8];
    assert(sgl_host_read_buffer(host, result, sizeof(out), (uint8_t *)out, sizeof(out)));
    assert(!memcmp(out, data, sizeof(data)));
    assert(!sgl_host_queue_in_flight(host));
    sgl_release(1, result);
    puts("PASS queued writes ordering across two frames");
}

static void test_render_and_winding(void) {
    // Fullscreen CCW triangle in NDC Y-up; back-face culling must keep it visible!
    static const char wgsl[] =
        "override gain: f32 = 1.0;\n"
        "@group(0) @binding(0) var<uniform> color: vec4f;\n"
        "@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {\n"
        "  let x = f32((i & 1u) << 2u) - 1.0;\n"
        "  let y = f32((i & 2u) << 1u) - 1.0;\n"
        "  return vec4f(x, y, 0.0, 1.0);\n"
        "}\n"
        "@fragment fn fs() -> @location(0) vec4f { return color * gain; }\n";

    uint64_t shader = sgl_shader(device, STR(wgsl));
    uint32_t lwords[] = {0, 2, 1, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t ubuf = sgl_buffer(device, 16, Uniform | CopyDst);
    float col[4] = {0.5f, 1.0f, 0.25f, 1.0f};
    sgl_write(queue, ubuf, (const uint8_t *)col, sizeof(col));
    uint64_t gwords[] = {0, 1, ubuf, 0, 16};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));

    uint32_t targets[] = {1, 0, 15};
    // samples=1, strip=0, cull=2(back), cw=0(CCW front)
    uint32_t state[10] = {1, 0, 2, 0, 0, 0, 0, 0, 0, 0};
    const char ov[] = "gain=0.5";
    uint64_t pipe = sgl_pipeline_3d(device, shader, &layout, 1, STR("vs"), STR("fs"),
                                    targets, 3, state, 10, STR(ov), NULL, 0);
    assert(pipe);

    uint64_t tex = sgl_texture(device, 4, 4, 1, 1, 1, Target | 4);
    uint64_t view = sgl_view(tex, 0, 1);
    uint64_t readback = sgl_buffer(device, 4 * 256, Readback);

    uint64_t enc = sgl_host_encoder_new(host);
    uint32_t ops[2] = {0, 1};
    float clears[4] = {0, 0, 0, 1};
    uint64_t pass = sgl_begin_render_3d(enc, &view, 1, NULL, 0, ops, 2, clears, 4,
                                        0, NULL, 0, 1.0f, 0, 0, UINT32_MAX, UINT32_MAX);
    assert(pass);
    sgl_set_pipeline(pass, pipe);
    sgl_set_group(pass, 0, group);
    sgl_draw_vertices(pass, 0, 3);
    sgl_end(pass);
    sgl_copy_texture_to_buffer(enc, tex, 0, 0, 0, 0, 4, 4, readback, 0, 256, 4);
    assert(sgl_host_encoder_submit(host, enc));

    uint8_t px[4 * 256];
    assert(sgl_host_read_buffer(host, readback, sizeof(px), px, sizeof(px)));
    // Expected: (0.25, 0.5, 0.125, 0.5) * 255 ≈ (64, 128, 32, 128)
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            const uint8_t *p = px + y * 256 + x * 4;
            assert(p[0] >= 62 && p[0] <= 66);
            assert(p[1] >= 126 && p[1] <= 130);
            assert(p[2] >= 30 && p[2] <= 34);
            assert(p[3] >= 126 && p[3] <= 130);
        }
    }

    sgl_release(1, readback);
    sgl_release(3, view);
    sgl_release(4, tex);
    sgl_release(8, pipe);
    sgl_release(7, group);
    sgl_release(1, ubuf);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS dynamic render pass + Y-up winding + override specialization");
}

static void test_compute_and_timings(void) {
    static const char wgsl[] =
        "@group(0) @binding(0) var<storage, read_write> data: array<u32, 8>;\n"
        "@compute @workgroup_size(8) fn cs(@builtin(global_invocation_id) id: vec3u) {\n"
        "  data[id.x] = (id.x + 1u) * 11u;\n"
        "}\n";
    uint64_t shader = sgl_shader(device, STR(wgsl));
    uint32_t lwords[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t buf = sgl_buffer(device, 32, Storage | CopySrc);
    uint64_t gwords[] = {0, 1, buf, 0, 32};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), NULL, 0);
    assert(pipe);

    uint64_t qpool = 0;
    uint32_t qslot = 0;
    bool timed = sgl_host_gpu_has_timestamps(host) && sgl_host_timing_init(host, 4);
    if (timed) qpool = sgl_host_timing_acquire(host, &qslot);

    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, qpool, timed ? 0 : UINT32_MAX, timed ? 1 : UINT32_MAX);
    assert(cp);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_dispatch(cp, 1, 1, 1);
    sgl_end_compute(cp);
    assert(sgl_host_encoder_submit(host, enc));
    if (timed) sgl_host_timing_mark_submitted(host, qslot, 2);

    uint32_t out[8] = {0};
    assert(sgl_host_read_buffer(host, buf, sizeof(out), (uint8_t *)out, sizeof(out)));
    for (uint32_t i = 0; i < 8; ++i) assert(out[i] == (i + 1u) * 11u);

    if (timed) {
        uint32_t rslot = 99;
        uint64_t ticks[2] = {0, 0};
        uint32_t got = sgl_host_timing_read(host, &rslot, ticks, 2);
        assert(got == 2 && rslot == qslot && ticks[1] >= ticks[0]);
    }

    sgl_release(9, pipe);
    sgl_release(7, group);
    sgl_release(1, buf);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS compute dispatch + GPU timestamp ring");
}

static void test_embedded_slang_spv(void) {
    // Generated offline by Slang 2026.24.2 (-target spirv -fvk-use-entrypoint-name):
    //   [[vk::binding(0, 0)]] RWStructuredBuffer<uint> dst;
    //   [shader("compute")][numthreads(4, 1, 1)]
    //   void cs(uint3 id : SV_DispatchThreadID) { dst[id.x] = (id.x + 3u) * 13u; }
    static const char spv[] =
        "//sgl:spv cs\n"
        "AwIjBwADAQAAACgAGwAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABQAFAAAAAgAAAGNzAAAJAAAA"
        "EAAGAAIAAAARAAAABAAAAAEAAAABAAAAAwADAAsAAAABAAAABQAHAA8AAABSV1N0cnVjdHVyZWRCdWZm"
        "ZXIAAAYABgAPAAAAAAAAAF9fbWVtYmVyMAAAAAUAAwASAAAAZHN0AAUAAwACAAAAY3MAAEcABAAJAAAA"
        "CwAAABwAAABHAAQAEAAAAAYAAAAEAAAARwADAA8AAAADAAAASAAFAA8AAAAAAAAAIwAAAAAAAABHAAQA"
        "EgAAACEAAAAAAAAARwAEABIAAAAiAAAAAAAAABMAAgABAAAAIQADAAMAAAABAAAAFQAEAAUAAAAgAAAA"
        "AAAAABcABAAGAAAABQAAAAMAAAAgAAQACAAAAAEAAAAGAAAAFQAEAAsAAAAgAAAAAQAAACsABAALAAAA"
        "DAAAAAAAAAAgAAQADQAAAAIAAAAFAAAAHQADABAAAAAFAAAAHgADAA8AAAAQAAAAIAAEABEAAAACAAAA"
        "DwAAACsABAAFAAAAFgAAAAMAAAArAAQABQAAABgAAAANAAAAOwAEAAgAAAAJAAAAAQAAADsABAARAAAA"
        "EgAAAAIAAAA2AAUAAQAAAAIAAAAAAAAAAwAAAPgAAgAEAAAAPQAEAAYAAAAHAAAACQAAAFEABQAFAAAA"
        "CgAAAAcAAAAAAAAAQQAGAA0AAAAOAAAAEgAAAAwAAAAKAAAAPQAEAAYAAAATAAAACQAAAFEABQAFAAAA"
        "FAAAABMAAAAAAAAAgAAFAAUAAAAVAAAAFAAAABYAAACEAAUABQAAABcAAAAVAAAAGAAAAD4AAwAOAAAA"
        "FwAAAP0AAQA4AAEA\n";
    uint64_t shader = sgl_shader(device, STR(spv));
    uint32_t lwords[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t buf = sgl_buffer(device, 16, Storage | CopySrc);
    uint64_t gwords[] = {0, 1, buf, 0, 16};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), NULL, 0);
    assert(pipe);
    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, 0, UINT32_MAX, UINT32_MAX);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_dispatch(cp, 1, 1, 1);
    sgl_end_compute(cp);
    assert(sgl_host_encoder_submit(host, enc));
    uint32_t out[4] = {0};
    assert(sgl_host_read_buffer(host, buf, sizeof(out), (uint8_t *)out, sizeof(out)));
    for (uint32_t i = 0; i < 4; ++i) assert(out[i] == (i + 3u) * 13u);
    sgl_release(9, pipe);
    sgl_release(7, group);
    sgl_release(1, buf);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS Slang precompiled //sgl:spv compute execution");
}

static void test_slang_runtime(void) {
    if (!sgl_slang_vk_available()) {
        puts("SKIP Slang runtime test (SGL_SLANG_LIB not loaded)");
        return;
    }
    static const char slang[] =
        "//sgl:slang\n"
        "[[vk::binding(0, 0)]] RWStructuredBuffer<uint> dst;\n"
        "[shader(\"compute\")][numthreads(4, 1, 1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) { dst[id.x] = (id.x + 2u) * 7u; }\n";
    uint64_t shader = sgl_shader(device, STR(slang));
    uint32_t lwords[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t buf = sgl_buffer(device, 16, Storage | CopySrc);
    uint64_t gwords[] = {0, 1, buf, 0, 16};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), NULL, 0);
    assert(pipe);
    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, 0, UINT32_MAX, UINT32_MAX);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_dispatch(cp, 1, 1, 1);
    sgl_end_compute(cp);
    assert(sgl_host_encoder_submit(host, enc));
    uint32_t out[4] = {0};
    assert(sgl_host_read_buffer(host, buf, sizeof(out), (uint8_t *)out, sizeof(out)));
    for (uint32_t i = 0; i < 4; ++i) assert(out[i] == (i + 2u) * 7u);
    sgl_release(9, pipe);
    sgl_release(7, group);
    sgl_release(1, buf);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS Slang -> SPIR-V compute execution");
}

int main(void) {
    host = sgl_host_gpu_open_headless();
    assert(host);
    device = sgl_host_gpu_device(host);
    queue = sgl_host_gpu_queue(host);
    assert(device && queue);
    assert(sgl_limit(device, 30) == 2); // SPIR-V target

    test_headless_frames();
    test_ordering();
    test_render_and_winding();
    test_diagnostic_readback(host, device, queue);
    test_compute_and_timings();
    test_embedded_slang_spv();
    test_slang_runtime();

    assert(!sgl_host_gpu_error(host));
    sgl_host_gpu_close(host);
    puts("ALL VULKAN CORE TESTS PASSED");
    return 0;
}
