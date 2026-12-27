// SPDX-License-Identifier: MIT OR Apache-2.0
// Headless Direct3D 12 bindless ray_maps + DXR Tier 1.1 inline ray query test suite.
#include "d3d12_internal.h"
#include <cassert>
#include <cstdio>
#include <cstring>

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static uint64_t host, device, queue;

static void check_ray_map_pixels(const char *source) {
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

    assert(dst && layout && group);
    uint64_t sh = sgl_shader(device, reinterpret_cast<const uint8_t *>(source), std::strlen(source));
    // The renderer binds both arrays in group two.
    uint64_t empty = sgl_layout_ex(device, nullptr, 0);
    const uint64_t layouts[] = {layout, empty, maps};
    uint64_t pipe = sgl_compute_pipeline_ex(device, sh, layouts, COUNT(layouts),
                                            reinterpret_cast<const uint8_t *>("cs"), 2, nullptr, 0);
    sgl_release(6, empty);
    assert(pipe);
    sgl_release(5, sh);

    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, 0, UINT32_MAX, UINT32_MAX);
    assert(cp);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_set_compute_group(cp, 2, table);
    sgl_dispatch(cp, 1, 1, 1);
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
}

static void test_ray_maps() {
    if (!sgl_limit(device, 17)) {
        puts("SKIP D3D12 ray_maps (tier < 2)");
        return;
    }
    check_ray_map_pixels(
        "//sgl:hlsl\n"
        "RWByteAddressBuffer pixels : register(u0, space0);\n"
        "Texture2D<float4> maps[2] : register(t0, space2);\n"
        "SamplerState filters[18] : register(s1, space2);\n"
        "[numthreads(4,1,1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) {\n"
        "  float4 c = maps[NonUniformResourceIndex(id.x / 2u)].SampleLevel(filters[NonUniformResourceIndex(17u * (id.x % 2u))], float2(1.25, 0.5), 0.0);\n"
        "  uint4 q = uint4(round(saturate(c) * 255.0));\n"
        "  pixels.Store(id.x * 4, q.x | (q.y << 8) | (q.z << 16) | (q.w << 24));\n"
        "}\n");
    puts("PASS D3D12 HLSL bindless ray_maps released before submit");
    check_ray_map_pixels(
        "//sgl:slang\n"
        "[[vk::binding(0,0)]] RWStructuredBuffer<uint> pixels;\n"
        "[[vk::binding(0,2)]] Texture2D<float4> maps[];\n"
        "[[vk::binding(1,2)]] SamplerState filters[];\n"
        "[numthreads(4,1,1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) {\n"
        "  float4 c = maps[NonUniformResourceIndex(id.x / 2u)].SampleLevel(\n"
        "      filters[NonUniformResourceIndex(17u * (id.x % 2u))], float2(1.25, 0.5), 0.0);\n"
        "  uint4 q = uint4(round(saturate(c) * 255.0));\n"
        "  pixels[id.x] = q.x | (q.y << 8) | (q.z << 16) | (q.w << 24);\n"
        "}\n");
    puts("PASS D3D12 Slang bindless ray_maps released before submit");

    // Slang shares a type for these two arrays. Pipeline creation rejects a
    // shader that uses group 2's four descriptors for group 3's two slots.
    static const char source[] =
        "//sgl:slang\n"
        "[[vk::binding(0,0)]] RWStructuredBuffer<float4> pixels;\n"
        "[[vk::binding(0,2)]] Texture2D<float4> maps[];\n"
        "[[vk::binding(0,3)]] Texture2D<float4> other[];\n"
        "[numthreads(2,1,1)]\n"
        "void cs(uint3 id : SV_DispatchThreadID) {\n"
        "  pixels[id.x] = maps[NonUniformResourceIndex(id.x)].Load(int3(0,0,0)) +\n"
        "                 other[NonUniformResourceIndex(id.x)].Load(int3(0,0,0));\n"
        "}\n";
    uint64_t shader = sgl_shader(device, reinterpret_cast<const uint8_t *>(source), sizeof(source) - 1);
    const uint32_t words[] = {0, 4, 8, 0};
    const uint64_t layouts[] = {sgl_layout_ex(device, words, COUNT(words)), sgl_layout_ex(device, nullptr, 0),
                                sgl_layout_ray_maps(device, 2), sgl_layout_ray_maps(device, 1)};
    uint64_t pipe = sgl_compute_pipeline_ex(device, shader, layouts, COUNT(layouts),
                                            reinterpret_cast<const uint8_t *>("cs"), 2, nullptr, 0);
    assert(pipe);
    sgl_release(9, pipe);
    for (uint64_t layout : layouts) sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS D3D12 Slang ray map arrays with different lengths");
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
