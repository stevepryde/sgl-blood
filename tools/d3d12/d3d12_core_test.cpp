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
enum { CopySrc = 4, CopyDst = 8, Vertex = 32, Uniform = 64, Storage = 128, Readback = 9, Target = 17 };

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

static void test_compute_and_timings() {
    static const char hlsl[] =
        "//sgl:hlsl\n"
        "RWByteAddressBuffer data : register(u0, space0);\n"
        "[numthreads(8, 1, 1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) { data.Store(id.x * 4, (id.x + 1u) * 11u); }\n";
    uint64_t shader = sgl_shader(device, STR(hlsl));
    uint32_t lwords[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t buf = sgl_buffer(device, 32, Storage | CopySrc);
    uint64_t gwords[] = {0, 1, buf, 0, 32};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, STR("cs"), nullptr, 0);
    assert(pipe);

    uint64_t qpool = 0;
    uint32_t qslot = 0;
    bool timed = sgl_host_gpu_has_timestamps(host) && sgl_host_timing_init(host, 4);
    if (timed) qpool = sgl_host_timing_acquire(host, &qslot);

    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, qpool, timed ? 0 : UINT32_MAX, timed ? 1 : UINT32_MAX);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_dispatch(cp, 1, 1, 1);
    sgl_end_compute(cp);
    assert(sgl_host_encoder_submit(host, enc));
    if (timed) sgl_host_timing_mark_submitted(host, qslot, 2);

    uint32_t out[8] = {0};
    assert(sgl_host_read_buffer(host, buf, sizeof(out), reinterpret_cast<uint8_t *>(out), sizeof(out)));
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
    puts("PASS D3D12 compute + GPU timestamp ring");
}

int main() {
    host = sgl_host_gpu_open_headless();
    assert(host);
    device = sgl_host_gpu_device(host);
    queue = sgl_host_gpu_queue(host);
    assert(device && queue);
    assert(sgl_limit(device, 30) == 3); // HLSL SM 6.6 target

    test_headless_frames();
    test_render_hlsl();
    test_diagnostic_readback(host, device, queue);
    test_compute_and_timings();

    assert(!sgl_host_gpu_error(host));
    sgl_host_gpu_close(host);
    puts("ALL D3D12 CORE TESTS PASSED");
    return 0;
}
