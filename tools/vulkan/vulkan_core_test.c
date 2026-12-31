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

static void test_texture_self_copy(void) {
    const uint8_t pixel[] = {15, 37, 62, 91};
    uint64_t array = sgl_texture_ex(device, 2, 2, 2, 2, 1, 1, 7);
    uint64_t volume = sgl_texture_3d(device, 1, 1, 2, 1, 1, 3);
    uint64_t dst = sgl_buffer(device, 512, Readback);
    assert(array && volume && dst);
    sgl_write_texture(queue, array, 0, 0, 0, 1, 1, 4, pixel, sizeof(pixel));
    uint64_t enc = sgl_host_encoder_new(host);
    sgl_copy_texture(enc, array, 0, 0, array, 0, 1, 1, 1, 1);
    sgl_copy_texture(enc, array, 0, 1, array, 1, 0, 1, 1, 1);
    sgl_copy_texture_to_buffer(enc, array, 1, 0, 0, 0, 1, 1, dst, 0, 256, 1);
    sgl_copy_texture(enc, array, 1, 0, volume, 0, 0, 1, 1, 1);
    sgl_copy_texture(enc, volume, 0, 0, volume, 0, 1, 1, 1, 1);
    sgl_copy_texture_to_buffer(enc, volume, 0, 1, 0, 0, 1, 1, dst, 256, 256, 1);
    assert(sgl_host_encoder_submit(host, enc));
    uint8_t out[512];
    assert(sgl_host_read_buffer(host, dst, sizeof(out), out, sizeof(out)));
    assert(!memcmp(out, pixel, sizeof(pixel)) && !memcmp(out + 256, pixel, sizeof(pixel)));
    sgl_release(1, dst);
    sgl_release(4, volume);
    sgl_release(4, array);
    puts("PASS same-image copies between layers, mips and depth slices");
}

static void test_render_and_winding(void) {
    // Fullscreen CCW triangle in NDC Y-up; back-face culling must keep it visible!
    static const char slang[] =
        "//sgl:slang\n//sgl:module\n"
        "extern static const float gain = 1.0;\n"
        "[[vk::binding(0, 0)]] ConstantBuffer<float4> color;\n"
        "struct Vertex { float4 pos : SV_Position; nointerpolation uint batch : TEXCOORD0; };\n"
        "[shader(\"vertex\")] Vertex vs(uint i : SV_VulkanVertexID) {\n"
        "  float x = float((i & 1u) << 2u) - 1.0;\n"
        "  float y = float((i & 2u) << 1u) - 1.0;\n"
        "  return Vertex(float4(x, y, 0.0, 1.0), i / 4u);\n"
        "}\n"
        "[shader(\"fragment\")] float4 fs(Vertex v) : SV_Target0 { return color * gain * v.batch; }\n";

    uint64_t shader = sgl_shader(device, STR(slang));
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
    // The second batch needs absolute vertex indices 4..6 across the stage boundary.
    sgl_draw_vertices(pass, 4, 3);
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
    // Both arrays cross workgroup and storage layouts. Each of four bins
    // receives two invocations, and the workgroup sums start at zero.
    static const char slang[] =
        "//sgl:slang\n"
        "struct Bucket { uint sum; uint id; };\n"
        "struct Output { uint counts[4]; Bucket bins[4]; };\n"
        "[[vk::binding(0, 0)]] RWStructuredBuffer<Output> data;\n"
        "groupshared uint sums[4];\n"
        "groupshared Bucket bins[4];\n"
        "[shader(\"compute\")][numthreads(8, 1, 1)] void cs(uint i : SV_GroupIndex) {\n"
        "  if (i < 4u) sums[i] = 0;\n"
        "  GroupMemoryBarrierWithGroupSync();\n"
        "  InterlockedAdd(sums[i % 4u], i);\n"
        "  InterlockedAdd(data[0].counts[i % 4u], 1u);\n"
        "  GroupMemoryBarrierWithGroupSync();\n"
        "  if (i < 4u) bins[i] = Bucket(sums[i], i);\n"
        "  GroupMemoryBarrierWithGroupSync();\n"
        "  if (i == 0u) data[0].bins = bins;\n"
        "}\n";
    const uint32_t expected[] = {2, 2, 2, 2, 4, 0, 6, 1, 8, 2, 10, 3};
    uint64_t shader = sgl_shader(device, STR(slang));
    uint32_t lwords[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t buf = sgl_buffer(device, sizeof(expected), Storage | CopySrc | CopyDst);
    uint64_t gwords[] = {0, 1, buf, 0, sizeof(expected)};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), NULL, 0);
    assert(pipe);

    uint64_t qpool = 0;
    uint32_t qslot = 0;
    bool timed = sgl_host_gpu_has_timestamps(host) && sgl_host_timing_init(host, 4);
    if (timed) qpool = sgl_host_timing_acquire(host, &qslot);

    uint64_t enc = sgl_host_encoder_new(host);
    sgl_clear_buffer(enc, buf, 0, sizeof(expected));
    // Leave the first timestamp pair unused, as when an optional stage is skipped.
    uint64_t cp = sgl_begin_compute(enc, qpool, timed ? 2 : UINT32_MAX, timed ? 3 : UINT32_MAX);
    assert(cp);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_dispatch(cp, 1, 1, 1);
    sgl_end_compute(cp);
    assert(sgl_host_encoder_submit(host, enc));
    if (timed) sgl_host_timing_mark_submitted(host, qslot, 4);

    uint32_t out[COUNT(expected)] = {0};
    assert(sgl_host_read_buffer(host, buf, sizeof(out), (uint8_t *)out, sizeof(out)));
    assert(!memcmp(out, expected, sizeof(out)));

    if (timed) {
        uint32_t rslot = 99;
        uint64_t ticks[4] = {99, 99, 0, 0};
        uint32_t got = sgl_host_timing_read(host, &rslot, ticks, COUNT(ticks));
        assert(got == 4 && rslot == qslot && !ticks[0] && !ticks[1] && ticks[3] >= ticks[2] && ticks[3]);
    }

    sgl_release(9, pipe);
    sgl_release(7, group);
    sgl_release(1, buf);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS compute dispatch + GPU timestamp ring");
}

static uint32_t submit_timing(void) {
    uint32_t slot;
    uint64_t pool = sgl_host_timing_acquire(host, &slot);
    assert(pool);
    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t pass = sgl_begin_compute(enc, pool, 0, 1);
    assert(pass);
    sgl_end_compute(pass);
    assert(sgl_host_encoder_submit_tracked(host, enc));
    sgl_host_timing_mark_submitted(host, slot, 2);
    return slot;
}

static void test_timing_wait(void) {
    if (!sgl_host_gpu_has_timestamps(host)) return;
    SglVkQueue *q = VK_OBJ(SglVkQueue, queue);
    assert(sgl_host_timing_init(host, 2));
    submit_timing();
    // Replacing a live ring must retire the commands borrowing its queries.
    assert(sgl_host_timing_init(host, 8));
    assert(!atomic_load(&q->in_flight) && !sgl_host_timing_wait(host));

    uint32_t slots[2];
    for (unsigned i = 0; i < COUNT(slots); ++i) slots[i] = submit_timing();
    assert(sgl_host_timing_busy(host) == 2 && slots[0] != slots[1]);
    // A full queue poll would also flush this later upload.
    uint64_t buf = sgl_buffer(device, sizeof(slots), CopyDst);
    assert(buf);
    sgl_write(queue, buf, (const uint8_t *)slots, sizeof(slots));
    uint64_t ticks[2];
    for (unsigned i = 0; i < COUNT(slots); ++i) {
        uint32_t slot = UINT32_MAX;
        assert(sgl_host_timing_wait(host));
        assert(sgl_host_timing_read(host, &slot, ticks, COUNT(ticks)) == 2);
        assert(slot == slots[i] && ticks[1] && ticks[1] >= ticks[0]);
    }
    assert(q->upload_cmd && !sgl_host_timing_busy(host));
    sgl_release(1, buf);

    // A completed slot must retire without yielding ticks on a failed device.
    submit_timing();
    assert(sgl_host_timing_wait(host));
    atomic_store(&q->dev->failed, true);
    assert(!sgl_host_timing_poll(host) && !sgl_host_timing_wait(host));
    assert(!sgl_host_timing_init(host, 2) && sgl_host_timing_busy(host) == 1);
    assert(!sgl_host_timing_read(host, NULL, ticks, COUNT(ticks)));
    assert(!sgl_host_timing_busy(host));
    sgl_host_gpu_clear_error(host);
    puts("PASS timing FIFO, ring replacement and failed device readback");
}

static void test_rolling_timings(void) {
    if (!sgl_host_gpu_has_timestamps(host)) return;
    assert(sgl_host_timing_init(host, 2));
    uint64_t buf = sgl_buffer(device, 4, CopyDst);
    assert(buf);
    // Keep one timing unread across a full wrap of the ring. Completed commands
    // and uploads must release the buffer even while their timestamps are pending.
    for (uint32_t i = 0; i < SGL_HOST_TIMING_SLOTS * 2; ++i) {
        uint32_t slot;
        uint64_t pool = sgl_host_timing_acquire(host, &slot);
        assert(pool);
        sgl_write(queue, buf, (const uint8_t *)&i, sizeof(i));
        uint64_t enc = sgl_host_encoder_new(host);
        sgl_clear_buffer(enc, buf, 0, 4);
        sgl_end_compute(sgl_begin_compute(enc, pool, 0, 1));
        assert(sgl_host_encoder_submit_tracked(host, enc));
        sgl_host_timing_mark_submitted(host, slot, 2);
        sgl_host_gpu_poll(host, 1);
        assert(atomic_load(&VK_OBJ(SglVkBuffer, buf)->hdr.refs) == 1);
        if (i) {
            uint64_t ticks[2];
            assert(sgl_host_timing_read(host, NULL, ticks, COUNT(ticks)) == 2);
            assert(ticks[1] && ticks[1] >= ticks[0]);
        }
    }
    uint64_t ticks[2];
    assert(sgl_host_timing_read(host, NULL, ticks, COUNT(ticks)) == 2);
    sgl_release(1, buf);
    puts("PASS completed references released with unread GPU timestamps");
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
    static const char slang[] =
        "//sgl:slang\n"
        "#ifndef FACTOR\n#define FACTOR 1\n#endif\n"
        "[[vk::binding(0, 0)]] RWStructuredBuffer<uint> dst;\n"
        "[shader(\"compute\")][numthreads(4, 1, 1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) { dst[id.x] = (id.x + 2u) * uint(FACTOR); }\n";
    uint64_t shader = sgl_shader(device, STR(slang));
    uint32_t lwords[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t buf = sgl_buffer(device, 16, Storage | CopySrc);
    uint64_t gwords[] = {0, 1, buf, 0, 16};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), STR("FACTOR=7"));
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
    // The warm stage must still reject a mismatched entry, and reflection
    // must describe the four lanes the preceding single dispatch wrote.
    SglSpvResult result = {0};
    assert(!sgl_slang_to_spv(STR(slang), 1, "cs", "FACTOR=7", &result));
    sgl_spv_free(&result);
    assert(sgl_slang_to_spv(STR(slang), 4, "cs", "FACTOR=7", &result));
    assert(result.workgroup_size[0] == COUNT(out) &&
           result.workgroup_size[1] == 1 && result.workgroup_size[2] == 1);
    sgl_spv_free(&result);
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
    test_texture_self_copy();
    test_render_and_winding();
    test_diagnostic_readback(host, device, queue);
    test_compute_and_timings();
    test_timing_wait();
    test_rolling_timings();
    test_embedded_slang_spv();
    test_slang_runtime();

    assert(!sgl_host_gpu_error(host));
    sgl_host_gpu_close(host);
    puts("ALL VULKAN CORE TESTS PASSED");
    return 0;
}
