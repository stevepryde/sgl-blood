// SPDX-License-Identifier: MIT OR Apache-2.0
// Headless Vulkan 1.3 bindless ray_maps + HW RT (VK_KHR_ray_query) test suite.
#include "vk_internal.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static uint64_t host, device, queue;

static uint64_t make_pipe(const char *src, uint64_t l0, uint64_t l1) {
    uint64_t sh = sgl_shader(device, (const uint8_t *)src, strlen(src));
    uint64_t p = sgl_compute_pipeline(device, sh, l0, l1, (const uint8_t *)"cs", 2, NULL, 0);
    assert(p);
    sgl_release(5, sh);
    return p;
}

static void test_ray_maps(bool standalone) {
    const char *src =
        "//sgl:slang\n"
        "[[vk::binding(0, 0)]] RWStructuredBuffer<uint> pixels;\n"
        "[[vk::binding(0, 1)]] Texture2D<float4> maps[];\n"
        "[[vk::binding(1, 1)]] SamplerState filters[];\n"
        "[shader(\"compute\")][numthreads(4, 1, 1)] void cs(uint i : SV_GroupIndex) {\n"
        "  float4 c = maps[NonUniformResourceIndex(i / 2u)].SampleLevel(\n"
        "      filters[NonUniformResourceIndex(17u * (i % 2u))], float2(1.25, 0.5), 0.0);\n"
        "  uint4 rgba = uint4(round(c * 255.0));\n"
        "  pixels[i] = rgba.x | rgba.y << 8 | rgba.z << 16 | rgba.w << 24;\n"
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
    uint64_t pipe;
    if (standalone) {
        // Exercise the raw binary path with Slang's runtime descriptor arrays.
        SglSpvResult spv = {0};
        if (!sgl_slang_to_spv((const uint8_t *)src, strlen(src), 4, "cs", NULL, &spv)) {
            fprintf(stderr, "Standalone ray map translation failed: %s\n", spv.error ? spv.error : "unknown");
            sgl_spv_free(&spv);
            abort();
        }
        uint64_t sh = sgl_shader(device, (const uint8_t *)spv.spv_words, spv.spv_len * sizeof(uint32_t));
        pipe = sgl_compute_pipeline(device, sh, layout, maps, (const uint8_t *)spv.entry_name,
                                    strlen(spv.entry_name), NULL, 0);
        sgl_spv_free(&spv);
        sgl_release(5, sh);
        assert(pipe);
    } else {
        pipe = make_pipe(src, layout, maps);
    }

    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, 0, UINT32_MAX, UINT32_MAX);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_set_compute_group(cp, 1, table);
    sgl_dispatch(cp, 1, 1, 1);
    sgl_end_compute(cp);
    // Release bindless group before submit to prove encoder retains it!
    sgl_release(7, table);
    assert(sgl_host_encoder_submit(host, enc));

    uint8_t pixels[16];
    assert(sgl_host_read_buffer(host, dst, sizeof(pixels), pixels, sizeof(pixels)));
    const uint8_t expected[] = {0,255,0,255, 255,0,0,255, 99,33,77,255, 0,0,255,255};
    assert(!memcmp(pixels, expected, sizeof(expected)));

    sgl_release(7, group);
    sgl_release(9, pipe);
    sgl_release(6, layout);
    sgl_release(6, maps);
    sgl_release(1, dst);
    printf("PASS Vulkan bindless ray_maps (%s) released before submit, 4 exact RGBA pixels\n",
           standalone ? "raw SPIR-V" : "runtime Slang");
}

static void test_hw_rt(void) {
    if (!sgl_limit(device, 18)) {
        puts("SKIP HW RT test (device lacks VK_KHR_ray_query)");
        return;
    }
    const char *src =
        "//sgl:slang\n"
        "[[vk::binding(0, 0)]] RaytracingAccelerationStructure scene;\n"
        "[[vk::binding(1, 0)]] RWStructuredBuffer<uint4> hits;\n"
        "[shader(\"compute\")][numthreads(1, 1, 1)] void cs(uint3 id : SV_DispatchThreadID) {\n"
        "  RayQuery<RAY_FLAG_NONE> q;\n"
        "  RayDesc ray = RayDesc(float3(0, 3.25, 4.75), 0.01, float3(1, 0, 0), 10.0);\n"
        "  q.TraceRayInline(scene, RAY_FLAG_NONE, 1u << id.x, ray);\n"
        "  while (q.Proceed()) {}\n"
        "  if (q.CommittedStatus() == COMMITTED_TRIANGLE_HIT) {\n"
        "    hits[id.x] = uint4(1u, q.CommittedInstanceID(), uint(round(q.CommittedRayT() * 100.0)), 0u);\n"
        "  } else { hits[id.x] = uint4(0u); }\n"
        "}\n";

    float vertices[] = {0,0,0, 0,1,0, 0,0,1};
    uint32_t indices[] = {0,1,2};
    uint64_t vb = sgl_buffer(device, sizeof(vertices), 8);
    uint64_t ib = sgl_buffer(device, sizeof(indices), 8);
    sgl_write(queue, vb, (const uint8_t *)vertices, sizeof(vertices));
    sgl_write(queue, ib, (const uint8_t *)indices, sizeof(indices));
    uint32_t sizes[] = {3, 3, 1}, count = 1;
    uint64_t blas = sgl_blas_create(device, sizes, COUNT(sizes), 3);
    assert(blas);
    uint64_t geom[] = {vb, 12, 0, 3, ib, 0, 3, 1};
    uint64_t enc = sgl_host_encoder_new(host);
    sgl_build_accel(enc, &blas, 1, &count, 1, geom, COUNT(geom), 0, NULL, 0, NULL, 0, NULL, 0);
    assert(sgl_host_encoder_submit(host, enc));
    sgl_release(1, vb);
    sgl_release(1, ib);

    sgl_blas_prepare_compact(blas);
    assert(sgl_blas_compact_status(blas) == 2);
    uint64_t cblas = sgl_blas_compact(queue, blas);
    assert(cblas);
    sgl_release(12, blas);

    uint64_t tlas = sgl_tlas_create(device, 2, 2);
    assert(tlas);
    uint64_t inst_blas[2] = {cblas, cblas};
    uint32_t meta[4] = {42u, 1u, 77u, 2u};
    float xforms[24] = {
        1,0,0, 2.0f,  0,1,0, 3.0f,  0,0,1, 4.5f,
        1,0,0, 5.0f,  0,1,0, 3.0f,  0,0,1, 4.5f,
    };
    enc = sgl_host_encoder_new(host);
    sgl_build_accel(enc, NULL, 0, NULL, 0, NULL, 0, tlas, inst_blas, 2, meta, 4, xforms, 24);
    assert(sgl_host_encoder_submit(host, enc));

    uint64_t hits = sgl_buffer(device, 48, 128 | 4);
    uint32_t lwords[] = {0, 4, 30, 0, 1, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, lwords, COUNT(lwords));
    uint64_t gwords[] = {0, 4, tlas, 0, 0, 1, 1, hits, 0, 48};
    uint64_t group = sgl_group_ex(device, layout, gwords, COUNT(gwords));
    uint64_t pipe = make_pipe(src, layout, 0);

    enc = sgl_host_encoder_new(host);
    uint64_t cp = sgl_begin_compute(enc, 0, UINT32_MAX, UINT32_MAX);
    sgl_set_compute_pipeline(cp, pipe);
    sgl_set_compute_group(cp, 0, group);
    sgl_dispatch(cp, 3, 1, 1);
    sgl_end_compute(cp);
    assert(sgl_host_encoder_submit(host, enc));

    uint32_t out[12] = {0};
    assert(sgl_host_read_buffer(host, hits, sizeof(out), (uint8_t *)out, sizeof(out)));
    assert(out[0] == 1 && out[1] == 42 && out[2] == 200);
    assert(out[4] == 1 && out[5] == 77 && out[6] == 500);
    assert(out[8] == 0);

    sgl_release(9, pipe);
    sgl_release(7, group);
    sgl_release(6, layout);
    sgl_release(1, hits);
    sgl_release(13, tlas);
    sgl_release(12, cblas);
    puts("PASS Vulkan BLAS compaction + TLAS + VK_KHR_ray_query exact hits");
}

int main(void) {
    host = sgl_host_gpu_open_headless();
    assert(host);
    device = sgl_host_gpu_device(host);
    queue = sgl_host_gpu_queue(host);
    if (sgl_limit(device, 17)) {
        test_ray_maps(false);
        test_ray_maps(true);
    } else {
        puts("SKIP ray_maps (device lacks descriptor indexing)");
    }
    test_hw_rt();
    assert(!sgl_host_gpu_error(host));
    sgl_host_gpu_close(host);
    puts("ALL VULKAN ACCEL TESTS PASSED");
    return 0;
}
