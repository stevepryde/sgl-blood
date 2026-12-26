// SPDX-License-Identifier: MIT OR Apache-2.0
// Headless Direct3D 12 bindless ray_maps + DXR Tier 1.1 inline ray query test suite.
#include "d3d12_internal.h"
#include <cassert>
#include <cstdio>
#include <cstring>

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static uint64_t host, device, queue;

static void test_ray_maps() {
    if (!sgl_limit(device, 17)) {
        puts("SKIP D3D12 ray_maps (tier < 2)");
        return;
    }
    const char *hlsl =
        "//sgl:hlsl\n"
        "RWByteAddressBuffer pixels : register(u0, space0);\n"
        "Texture2D<float4> maps[2] : register(t0, space1);\n"
        "SamplerState filters[18] : register(s1, space1);\n"
        "[numthreads(1,1,1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) {\n"
        "  float4 c = maps[id.x / 2u].SampleLevel(filters[17u * (id.x % 2u)], float2(1.25, 0.5), 0.0);\n"
        "  uint4 q = uint4(round(saturate(c) * 255.0));\n"
        "  pixels.Store(id.x * 4, q.x | (q.y << 8) | (q.z << 16) | (q.w << 24));\n"
        "}\n";
    uint64_t maps = sgl_layout_ray_maps(device, 1);
    uint64_t views[2], samplers[18];
    const uint8_t texels[][8] = {{255,0,0,255, 0,255,0,255}, {0,0,255,255, 99,33,77,255}};
    for (unsigned i = 0; i < 2; ++i) {
        uint64_t tex = sgl_texture(device, 2, 1, 1, 1, 1, 6);
        sgl_write_texture(queue, tex, 0, 0, 0, 2, 1, 8, texels[i], 8);
        views[i] = sgl_view(tex, 0, 1);
        sgl_release(4, tex);
    }
    for (unsigned i = 0; i < COUNT(samplers); ++i)
        samplers[i] = sgl_sampler_filter(device, 0, 0, i == 17, 1);
    uint64_t table = sgl_group_ray_maps(device, maps, views, COUNT(views), samplers, COUNT(samplers));
    assert(table);
    for (unsigned i = 0; i < COUNT(views); ++i) sgl_release(3, views[i]);
    for (unsigned i = 0; i < COUNT(samplers); ++i) sgl_release(2, samplers[i]);

    uint64_t dst = sgl_buffer(device, 16, 128 | 4);
    uint32_t words[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, words, COUNT(words));
    uint64_t bindings[] = {0, 1, dst, 0, 16};
    uint64_t group = sgl_group_ex(device, layout, bindings, COUNT(bindings));

    uint64_t sh = sgl_shader(device, reinterpret_cast<const uint8_t *>(hlsl), std::strlen(hlsl));
    uint64_t pipe = sgl_compute_pipeline(device, sh, layout, maps, reinterpret_cast<const uint8_t *>("cs"), 2, nullptr, 0);
    assert(pipe);
    sgl_release(5, sh);

    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, 0, UINT32_MAX, UINT32_MAX);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_set_compute_group(cp, 1, table);
    sgl_dispatch(cp, 4, 1, 1);
    sgl_end_compute(cp);
    sgl_release(7, table);
    assert(sgl_host_encoder_submit(host, enc));

    uint8_t pixels[16];
    assert(sgl_host_read_buffer(host, dst, sizeof(pixels), pixels, sizeof(pixels)));
    const uint8_t expected[] = {0,255,0,255, 255,0,0,255, 99,33,77,255, 0,0,255,255};
    assert(!std::memcmp(pixels, expected, sizeof(expected)));

    sgl_release(7, group);
    sgl_release(9, pipe);
    sgl_release(6, layout);
    sgl_release(6, maps);
    sgl_release(1, dst);
    puts("PASS D3D12 bindless ray_maps released before submit");
}

int main() {
    host = sgl_host_gpu_open_headless();
    assert(host);
    device = sgl_host_gpu_device(host);
    queue = sgl_host_gpu_queue(host);
    test_ray_maps();
    assert(!sgl_host_gpu_error(host));
    sgl_host_gpu_close(host);
    puts("ALL D3D12 ACCEL TESTS PASSED");
    return 0;
}
