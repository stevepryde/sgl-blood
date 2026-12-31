// SPDX-License-Identifier: MIT OR Apache-2.0
// Headless Direct3D 12 core test suite (runs on Windows HW GPU or WARP with D3D12 Debug Layer).
#include "d3d12_internal.h"
#include <cassert>
#include <cstdio>
#include <cstring>
#include "../diagnostic_readback_test.h"

#define STR(s) reinterpret_cast<const uint8_t *>(s), sizeof(s) - 1
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static uint64_t host, device, queue;
enum { CopySrc = 4, CopyDst = 8, Index = 16, Vertex = 32, Uniform = 64, Storage = 128, Indirect = 256, Readback = 9, Target = 17 };

static void test_headless_frames() {
    uint64_t src = sgl_buffer(device, 4, CopySrc | CopyDst);
    uint64_t dst = sgl_buffer(device, 400, Readback);
    assert(src && dst);
    for (uint32_t i = 0; i < 100; ++i) {
        sgl_write(queue, src, reinterpret_cast<const uint8_t *>(&i), sizeof(i));
        uint64_t enc = sgl_host_encoder_new(host);
        // The queue write survives cancellation, the encoded clear must not.
        sgl_clear_buffer(enc, src, 0, 4);
        sgl_host_encoder_drop(enc);
        enc = sgl_host_encoder_new(host);
        sgl_copy_buffer(enc, src, 0, dst, 4 * i, 4);
        assert(sgl_host_encoder_submit(host, enc));
    }
    uint32_t values[100];
    assert(sgl_host_read_buffer(host, dst, sizeof(values), reinterpret_cast<uint8_t *>(values), sizeof(values)));
    for (unsigned i = 0; i < COUNT(values); ++i) assert(values[i] == i);
    sgl_release(1, src);
    sgl_release(1, dst);
    puts("PASS 100 headless D3D12 frames + dropped clears");
}

static void test_render_hlsl() {
    static const char hlsl[] =
        "//sgl:hlsl\n"
        "cbuffer ColorBuf : register(b0, space0) { float4 color; };\n"
        "float4 vs(uint i : SV_VertexID) : SV_Position {\n"
        "  float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };\n"
        "  return float4(pos[i], 0.0, 1.0);\n"
        "}\n"
        "float4 fs() : SV_Target0 { return color; }\n";
    uint64_t shader = sgl_shader(device, STR(hlsl));
    uint32_t lwords[] = {0, 2, 1, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t ubuf = sgl_buffer(device, 256, Uniform | CopyDst);
    float col[4] = {0.25f, 0.5f, 0.125f, 1.0f};
    sgl_write(queue, ubuf, reinterpret_cast<const uint8_t *>(col), sizeof(col));
    uint64_t gwords[] = {0, 1, ubuf, 0, 256};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));

    uint32_t targets[] = {1, 0, 15};
    uint32_t state[10] = {1, 0, 2, 0, 0, 0, 0, 0, 0, 0};
    uint64_t pipe = sgl_pipeline_3d(device, shader, &layout, 1, STR("vs"), STR("fs"),
                                    targets, 3, state, 10, nullptr, 0, nullptr, 0);
    assert(pipe);

    // Render a 4x4 mip on the second layer. Copying it within this array
    // requires independent source and destination states on one resource.
    uint64_t tex = sgl_texture_ex(device, 8, 8, 2, 2, 1, 1, Target | 2 | 4);
    uint64_t view = sgl_view_mip(tex, 1, 1, 1, 1, 0);
    uint64_t rb = sgl_buffer(device, 4 * 256, Readback);

    uint64_t enc = sgl_host_encoder_new(host);
    uint32_t ops[2] = {0, 1};
    float clears[4] = {0, 0, 0, 1};
    uint64_t pass = sgl_begin_render_3d(enc, &view, 1, nullptr, 0, ops, 2, clears, 4,
                                        0, nullptr, 0, 1.0f, 0, 0, UINT32_MAX, UINT32_MAX);
    assert(pass);
    sgl_set_pipeline(pass, pipe);
    sgl_set_group(pass, 0, group);
    sgl_draw_vertices(pass, 0, 3);
    sgl_end(pass);
    sgl_copy_texture(enc, tex, 1, 1, tex, 0, 0, 4, 4, 1);
    sgl_copy_texture_to_buffer(enc, tex, 0, 0, 0, 0, 4, 4, rb, 0, 256, 4);
    assert(sgl_host_encoder_submit(host, enc));

    uint8_t px[4 * 256];
    assert(sgl_host_read_buffer(host, rb, sizeof(px), px, sizeof(px)));
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            const uint8_t *p = px + y * 256 + x * 4;
            assert(p[0] >= 62 && p[0] <= 66);
            assert(p[1] >= 126 && p[1] <= 130);
            assert(p[2] >= 30 && p[2] <= 34);
            assert(p[3] == 255);
        }
    }
    sgl_release(1, rb);
    sgl_release(3, view);
    sgl_release(4, tex);
    sgl_release(8, pipe);
    sgl_release(7, group);
    sgl_release(1, ubuf);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS D3D12 HLSL render pass + array mip copy + readback");
}

static void test_slang_draw_offsets() {
    // As in the fullscreen passes, the PS reads position but skips a VS
    // varying. The unused uint3 must not shift SV_Position into another register.
    static const char slang[] =
        "//sgl:slang\n"
        "struct V { float4 position : SV_Position; nointerpolation uint2 ids : TEXCOORD0;\n"
        "  nointerpolation uint3 extra : TEXCOORD1; };\n"
        "[shader(\"vertex\")] V vs(float2 p : TEXCOORD0, uint v : SV_VulkanVertexID, uint i : SV_VulkanInstanceID) {\n"
        "  V result = {float4(p, 0, 1), uint2(v / 3u, i), uint3(v, i, v)}; return result;\n"
        "}\n"
        "[shader(\"fragment\")] uint2 fs(float4 position : SV_Position, nointerpolation uint2 ids : TEXCOORD0) : SV_Target0 {\n"
        "  return ids | uint2(0, uint(position.x) << 8);\n"
        "}\n";
    uint64_t shader = sgl_shader(device, STR(slang));
    const uint32_t attr[] = {0, 8, 0, 0, 0, 1};
    uint64_t pipe = sgl_pipeline(device, shader, 0, 0, STR("vs"), STR("fs"), 20, 1, 0, 0,
                                 nullptr, 0, attr, COUNT(attr));
    assert(pipe);
    sgl_release(5, shader);

    // Each triangle reports its vertex stream position and instance, with
    // the pixel column in the next byte above the instance.
    const float positions[] = {-1,-1, 3,-1, -1,3, -1,-1, 3,-1, -1,3, -1,-1, 3,-1, -1,3};
    const uint32_t indices[] = {0, 1, 2, 9, 10, 11};
    const uint32_t args[] = {0, 3,1,0,4, 3,1,3,7, 3,1,3,uint32_t(-3),9};
    uint64_t vb = sgl_buffer(device, sizeof(positions), Vertex | CopyDst);
    uint64_t ib = sgl_buffer(device, sizeof(indices), Index | CopyDst);
    uint64_t ab = sgl_buffer(device, sizeof(args), Indirect | CopyDst);
    sgl_write(queue, vb, reinterpret_cast<const uint8_t *>(positions), sizeof(positions));
    sgl_write(queue, ib, reinterpret_cast<const uint8_t *>(indices), sizeof(indices));
    sgl_write(queue, ab, reinterpret_cast<const uint8_t *>(args), sizeof(args));

    uint64_t tex = sgl_texture(device, 4, 1, 1, 20, 1, Target);
    uint64_t view = sgl_view(tex, 0, 1);
    uint64_t rb = sgl_buffer(device, 256, Readback);
    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t pass = sgl_begin(enc, view, 0, 0, 0, 1, 0, UINT32_MAX, UINT32_MAX);
    assert(pass && rb && vb && ib && ab);
    // The retained renderer binds caster streams before selecting the PSO.
    sgl_vertex(pass, 0, vb);
    sgl_index(pass, ib);
    sgl_set_pipeline(pass, pipe);
    sgl_set_scissor(pass, 0, 0, 1, 1);
    sgl_draw_vertices(pass, 6, 3);
    sgl_set_scissor(pass, 1, 0, 1, 1);
    sgl_multi_draw_indirect(pass, ab, 4, 2);
    sgl_set_scissor(pass, 2, 0, 1, 1);
    sgl_draw_indexed_indirect(pass, ab, 36);
    sgl_set_scissor(pass, 3, 0, 1, 1);
    sgl_draw_indexed(pass, 3, 1, 0, 3, 5);
    sgl_end(pass);
    sgl_copy_texture_to_buffer(enc, tex, 0, 0, 0, 0, 4, 1, rb, 0, 256, 1);
    sgl_release(8, pipe);
    sgl_release(1, ab);
    sgl_release(1, ib);
    sgl_release(1, vb);
    sgl_release(3, view);
    sgl_release(4, tex);
    assert(sgl_host_encoder_submit(host, enc));
    uint32_t pixels[8];
    assert(sgl_host_read_buffer(host, rb, sizeof(pixels), reinterpret_cast<uint8_t *>(pixels), sizeof(pixels)));
    const uint32_t expected[] = {2,0, 1,0x107, 2,0x209, 1,0x305};
    assert(!std::memcmp(pixels, expected, sizeof(expected)));
    sgl_release(1, rb);
    puts("PASS D3D12 Slang direct and indirect vertex and instance offsets");
}

static void test_compute_and_timings() {
    static const char slang[] =
        "//sgl:slang\n"
        "[[vk::binding(0,0)]] RWStructuredBuffer<uint4> data;\n"
        "[[vk::binding(1,0)]] StructuredBuffer<uint> metadata;\n"
        "[numthreads(8, 1, 1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) {\n"
        "  uint3 grid = spirv_asm { result:$$uint3 = OpLoad builtin(NumWorkgroups:uint3); };\n"
        "  if (all(id == 0)) data[SLOT] = uint4(grid, metadata[0]);\n"
        "}\n";
    uint64_t shader = sgl_shader(device, STR(slang));
    uint32_t lwords[] = {0, 4, 8, 0, 1, 4, 2, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t buf = sgl_buffer(device, 32, Storage | CopySrc);
    // The first word is shader metadata, followed by three indirect counts.
    uint64_t args = sgl_buffer(device, 16, Indirect | Storage | CopyDst);
    uint64_t gwords[] = {0, 1, buf, 0, 32, 1, 1, args, 0, 16};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t direct = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), STR("SLOT=0"));
    uint64_t indirect = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), STR("SLOT=1"));
    const uint32_t counts[] = {42, 1, 2, 3};
    sgl_write(queue, args, reinterpret_cast<const uint8_t *>(counts), sizeof(counts));
    assert(direct && indirect && args && group);

    // Keep a second indirect dispatch pending on disjoint buffers. Recording
    // the live dispatch below must not conflict over the device's scratch.
    const uint32_t dropped_counts[] = {13, 4, 1, 1};
    uint64_t dropped_args = sgl_buffer(device, sizeof(dropped_counts), Indirect | Storage | CopyDst);
    sgl_write(queue, dropped_args, reinterpret_cast<const uint8_t *>(dropped_counts), sizeof(dropped_counts));
    uint64_t dropped_buf = sgl_buffer(device, 32, Storage);
    uint64_t dropped_words[] = {0, 1, dropped_buf, 0, 32, 1, 1, dropped_args, 0, 16};
    uint64_t dropped_group = sgl_group_ex(device, layout, dropped_words, COUNT(dropped_words));
    uint64_t dropped = sgl_host_encoder_new(host);
    uint64_t pass = sgl_begin_compute(dropped, 0, UINT32_MAX, UINT32_MAX);
    assert(pass && dropped_args && dropped_group);
    sgl_set_compute_pipeline(pass, indirect);
    sgl_set_compute_group(pass, 0, dropped_group);
    sgl_dispatch_indirect(pass, dropped_args, 4);
    sgl_end_compute(pass);
    sgl_release(7, dropped_group);
    sgl_release(1, dropped_buf);
    sgl_release(1, dropped_args);

    uint64_t qpool = 0;
    uint32_t qslot = 0;
    bool timed = sgl_host_gpu_has_timestamps(host) && sgl_host_timing_init(host, 4);
    if (timed) qpool = sgl_host_timing_acquire(host, &qslot);

    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, qpool, timed ? 0 : UINT32_MAX, timed ? 1 : UINT32_MAX);
    sgl_set_compute_pipeline(cp, direct);
    sgl_set_compute_group(cp, 0, group);
    sgl_dispatch(cp, 2, 1, 1);
    sgl_set_compute_pipeline(cp, indirect);
    sgl_dispatch_indirect(cp, args, 4);
    sgl_release(1, args);
    sgl_end_compute(cp);
    sgl_host_encoder_drop(dropped);
    assert(sgl_host_encoder_submit(host, enc));
    if (timed) sgl_host_timing_mark_submitted(host, qslot, 2);

    uint32_t out[8] = {0};
    assert(sgl_host_read_buffer(host, buf, sizeof(out), reinterpret_cast<uint8_t *>(out), sizeof(out)));
    const uint32_t expected[] = {2, 1, 1, 42, 1, 2, 3, 42};
    assert(!std::memcmp(out, expected, sizeof(expected)));

    if (timed) {
        uint32_t rslot = 99;
        uint64_t ticks[2] = {0, 0};
        uint32_t got = sgl_host_timing_read(host, &rslot, ticks, 2);
        assert(got == 2 && rslot == qslot && ticks[1] >= ticks[0]);
    }

    sgl_release(9, indirect);
    sgl_release(9, direct);
    sgl_release(7, group);
    sgl_release(1, buf);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS D3D12 Slang dispatch dimensions, overrides and GPU timestamps");
}

static uint32_t submit_timing() {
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

static void test_timing_wait() {
    if (!sgl_host_gpu_has_timestamps(host)) return;
    auto *q = d3d_obj<SglD3dQueue>(queue);
    assert(sgl_host_timing_init(host, 2));
    submit_timing();
    // Replacing a live ring must retire the commands borrowing its queries.
    assert(sgl_host_timing_init(host, 8));
    assert(!q->in_flight.load() && !sgl_host_timing_wait(host));

    uint32_t slots[2];
    for (unsigned i = 0; i < COUNT(slots); ++i) slots[i] = submit_timing();
    assert(sgl_host_timing_busy(host) == 2 && slots[0] != slots[1]);
    // A full queue poll would also flush this later upload.
    uint64_t buf = sgl_buffer(device, sizeof(slots), CopyDst);
    assert(buf);
    sgl_write(queue, buf, reinterpret_cast<const uint8_t *>(slots), sizeof(slots));
    uint64_t ticks[2];
    for (unsigned i = 0; i < COUNT(slots); ++i) {
        uint32_t slot = UINT32_MAX;
        assert(sgl_host_timing_wait(host));
        assert(sgl_host_timing_read(host, &slot, ticks, COUNT(ticks)) == 2);
        assert(slot == slots[i] && ticks[1] && ticks[1] >= ticks[0]);
    }
    assert(q->upload_list && !sgl_host_timing_busy(host));
    sgl_release(1, buf);

    // A completed slot must retire without yielding ticks on a failed device.
    submit_timing();
    assert(sgl_host_timing_wait(host));
    q->dev->failed.store(true);
    assert(!sgl_host_timing_poll(host) && !sgl_host_timing_wait(host));
    assert(!sgl_host_timing_init(host, 2) && sgl_host_timing_busy(host) == 1);
    assert(!sgl_host_timing_read(host, nullptr, ticks, COUNT(ticks)));
    assert(!sgl_host_timing_busy(host));
    sgl_host_gpu_clear_error(host);
    puts("PASS timing FIFO, ring replacement and failed device readback");
}

int main() {
    // One hour since boot plus seven ticks, well past the old overflow.
    assert(sgl_qpc_ns(36000000007ULL, 10000000ULL) == 3600000000700ULL);
    host = sgl_host_gpu_open_headless();
    assert(host);
    device = sgl_host_gpu_device(host);
    queue = sgl_host_gpu_queue(host);
    assert(device && queue);
    assert(sgl_limit(device, 30) == 3); // HLSL SM 6.6 target

    test_headless_frames();
    test_render_hlsl();
    test_slang_draw_offsets();
    test_diagnostic_readback(host, device, queue);
    test_compute_and_timings();
    test_timing_wait();

    assert(!sgl_host_gpu_error(host));
    sgl_host_gpu_close(host);
    puts("ALL D3D12 CORE TESTS PASSED");
    return 0;
}
