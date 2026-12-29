// SPDX-License-Identifier: MIT OR Apache-2.0
// MTL_DEBUG_LAYER=1 out/sgl-metal/metal_accel_test
#import "metal_internal.h"
#import <MetalFX/MetalFX.h>
#include <assert.h>
#include <stdio.h>

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static uint64_t host, device, queue;

static uint64_t pipeline(const char *source, uint64_t layout, uint64_t maps) {
    uint64_t shader = sgl_shader(device, (const uint8_t *)source, strlen(source));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, maps, (const uint8_t *)"cs", 2, NULL, 0);
    assert(pipe);
    sgl_release(5, shader);
    return pipe;
}

static void dispatch(uint64_t enc, uint64_t pipe, uint64_t group, uint64_t maps, unsigned count) {
    uint64_t pass = sgl_begin_compute(enc, 0, 0, 0);
    assert(pass && group);
    sgl_set_compute_pipeline(pass, pipe);
    sgl_set_compute_group(pass, 0, group);
    if (maps)
        sgl_set_compute_group(pass, 1, maps);
    sgl_dispatch(pass, count, 1, 1);
    sgl_end_compute(pass);
}

static void rayMaps(void) {
    const char *source =
        "//sgl:slang metal\n"
        "[[vk::binding(0,1)]] Texture2D<float4> ray_maps[];\n"
        "[[vk::binding(1,1)]] SamplerState ray_samplers[];\n"
        "[[vk::binding(0,0)]] RWStructuredBuffer<uint> pixels;\n"
        "[shader(\"compute\")][numthreads(1,1,1)] void cs(uint3 id:SV_DispatchThreadID) {\n"
        " let c=ray_maps[id.x/2].SampleLevel(ray_samplers[17*(id.x%2)],float2(1.25,0.5),0);\n"
        " uint4 bytes=uint4(round(c*255));\n"
        " pixels[id.x]=bytes.x | (bytes.y<<8) | (bytes.z<<16) | (bytes.w<<24); }";
    uint64_t maps = sgl_layout_ray_maps(device, 1);
    uint64_t views[2], samplers[18];
    const uint8_t texels[][8] = {{255,0,0,255, 0,255,0,255}, {0,0,255,255, 99,33,77,255}};
    for (unsigned i = 0; i < 2; i++) {
        uint64_t tex = sgl_texture(device, 2, 1, 1, 1, 1, 6);
        sgl_write_texture(queue, tex, 0, 0, 0, 2, 1, 8, texels[i], 8);
        views[i] = sgl_view(tex, 0, 1);
        sgl_release(4, tex);
    }
    for (unsigned i = 0; i < COUNT(samplers); i++)
        samplers[i] = sgl_sampler_filter(device, 0, 0, i == 17, 1);
    uint64_t table = sgl_group_ray_maps(device, maps, views, COUNT(views), samplers, COUNT(samplers));
    assert(table);
    for (unsigned i = 0; i < COUNT(views); i++)
        sgl_release(3, views[i]);
    for (unsigned i = 0; i < COUNT(samplers); i++)
        sgl_release(2, samplers[i]);

    uint64_t dst = sgl_buffer(device, 16, 128 | 4);
    uint32_t words[] = {0, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, words, COUNT(words));
    uint64_t bindings[] = {0, 1, dst, 0, 16};
    uint64_t group = sgl_group_ex(device, layout, bindings, COUNT(bindings));
    uint64_t pipe = pipeline(source, layout, maps);
    uint64_t enc = sgl_host_encoder_new(host);
    __weak id samplerTable = SGL_OBJECT(SglGroup *, table)->bindings[1].object;
    @autoreleasepool {
        dispatch(enc, pipe, group, table, 4);
        sgl_release(7, table);
    }
    assert(samplerTable);
    assert(sgl_host_encoder_submit(host, enc));
    uint8_t pixels[16];
    assert(sgl_host_read_buffer(host, dst, sizeof(pixels), pixels, sizeof(pixels)));
    // Clamp selects the right texel. Repeat wraps to the left texel.
    const uint8_t expected[] = {0,255,0,255, 255,0,0,255, 99,33,77,255, 0,0,255,255};
    assert(!memcmp(pixels, expected, sizeof(expected)));
    sgl_release(7, group);
    sgl_release(9, pipe);
    sgl_release(6, layout);
    sgl_release(6, maps);
    sgl_release(1, dst);
    puts("PASS bindless group released before submit, 4 exact RGBA pixels");
}

static uint64_t compactTriangle(void) {
    // Include nonzero vertex and index starts.
    float vertices[] = {9,9,9, 0,0,0, 1,0,0, 0,1,0};
    uint32_t indices[] = {0,0,0, 0,1,2};
    uint64_t vb = sgl_buffer(device, sizeof(vertices), 8), ib = sgl_buffer(device, sizeof(indices), 8);
    sgl_write(queue, vb, (const uint8_t *)vertices, sizeof(vertices));
    sgl_write(queue, ib, (const uint8_t *)indices, sizeof(indices));
    uint32_t sizes[] = {3, 3, 1}, count = 1;
    uint64_t blas = sgl_blas_create(device, sizes, COUNT(sizes), 3);
    assert(blas);
    uint64_t geometry[] = {vb, 12, 1, 3, ib, 3, 3, 1};
    uint64_t enc = sgl_host_encoder_new(host);
    sgl_build_accel(enc, &blas, 1, &count, 1, geometry, COUNT(geometry), 0, NULL, 0, NULL, 0, NULL, 0);
    assert(sgl_host_encoder_submit(host, enc));
    sgl_release(1, vb);
    sgl_release(1, ib);
    sgl_blas_prepare_compact(blas);
    sgl_host_gpu_poll(host, 1);
    assert(sgl_blas_compact_status(blas) == 2);
    uint64_t copy = sgl_blas_compact(queue, blas);
    assert(copy);
    sgl_release(12, blas);
    sgl_host_gpu_poll(host, 1);
    sgl_blas_prepare_compact(copy);
    assert(sgl_blas_compact_status(copy) == 2);
    return copy;
}

static void rays(void) {
    const char *source =
        "//sgl:slang metal\n"
        "[[vk::binding(0,0)]] RaytracingAccelerationStructure scene;\n"
        "[[vk::binding(1,0)]] RWStructuredBuffer<uint4> hits;\n"
        "[shader(\"compute\")][numthreads(1,1,1)] void cs(uint3 id:SV_DispatchThreadID) {\n"
        " RayQuery<0> q;\n"
        " RayDesc ray = {float3(0,3.25,4.75), 0.01, float3(1,0,0), 10.0};\n"
        " q.TraceRayInline(scene,0,1u<<id.x,ray);\n"
        " while(q.Proceed()){}\n"
        " hits[id.x]=q.CommittedStatus()==COMMITTED_TRIANGLE_HIT ?\n"
        " uint4(1u,asuint(q.CommittedRayT()),q.CommittedInstanceID(),q.CommittedPrimitiveIndex()):uint4(2u); }";
    uint64_t blas = compactTriangle(), tlas = sgl_tlas_create(device, 2, 2);
    assert(tlas);
    uint64_t handles[] = {blas, blas};
    uint32_t meta[] = {0xff123456, 0x102, 39, 4};
    float rows[] = {0,0,1,2, 0,1,0,3, -1,0,0,5, 0,0,1,6, 0,1,0,3, -1,0,0,5};
    uint32_t words[] = {0,4,30,0, 1,4,8,0};
    uint64_t layout = sgl_layout_ex(device, words, COUNT(words));
    uint64_t pipe = pipeline(source, layout, 0);
    enum { Builds = 6, Bytes = 48 };
    uint64_t dst = sgl_buffer(device, Bytes, 128 | 4 | 8), readback = sgl_buffer(device, Bytes * Builds, 9);
    uint64_t bindings[] = {0,4,tlas,0,0, 1,1,dst,0,Bytes};
    uint64_t group = sgl_group_ex(device, layout, bindings, COUNT(bindings));
    uint64_t enc = sgl_host_encoder_new(host);
    // Cross the initial ring before submission. Each query must see its own descriptors.
    for (unsigned i = 0; i < Builds; i++) {
        size_t n = i == Builds - 1 ? 0 : 2;
        rows[3] = 2 + i;
        sgl_clear_buffer(enc, dst, 0, Bytes);
        sgl_build_accel(enc, NULL, 0, NULL, 0, NULL, 0, tlas, handles, n, meta, n * 2, rows, n * 12);
        dispatch(enc, pipe, group, 0, 3);
        sgl_copy_buffer(enc, dst, 0, readback, Bytes * i, Bytes);
    }
    assert(sgl_host_encoder_submit(host, enc));
    struct Hit { uint32_t hit; float distance; uint32_t user, primitive; } hits[Builds][3];
    assert(sgl_host_read_buffer(host, readback, sizeof(hits), (uint8_t *)hits, sizeof(hits)));
    for (unsigned i = 0; i < Builds - 1; i++) {
        assert(hits[i][0].hit == 2);
        assert(hits[i][1].hit == 1 && hits[i][1].distance == 2 + i && hits[i][1].user == 0x123456);
        assert(hits[i][2].hit == 1 && hits[i][2].distance == 6 && hits[i][2].user == 39);
    }
    for (unsigned i = 0; i < 3; i++)
        assert(hits[Builds - 1][i].hit == 2);
    sgl_release(12, blas);
    blas = compactTriangle();
    // Give the TLAS sole ownership of A. Drop a rebuild that would
    // replace both its BLAS and the distance/user ID returned by the query.
    enc = sgl_host_encoder_new(host);
    rows[3] = 2;
    sgl_build_accel(enc, NULL, 0, NULL, 0, NULL, 0, tlas, &blas, 1, meta, 2, rows, 12);
    sgl_release(12, blas);
    assert(sgl_host_encoder_submit(host, enc));
    uint64_t other = compactTriangle();
    enc = sgl_host_encoder_new(host);
    sgl_build_accel(enc, NULL, 0, NULL, 0, NULL, 0, tlas, &other, 1, meta + 2, 2, rows + 12, 12);
    sgl_host_encoder_drop(enc);
    sgl_release(12, other);
    enc = sgl_host_encoder_new(host);
    sgl_clear_buffer(enc, dst, 0, Bytes);
    dispatch(enc, pipe, group, 0, 3);
    assert(sgl_host_encoder_submit(host, enc));
    struct Hit after[3];
    assert(sgl_host_read_buffer(host, dst, Bytes, (uint8_t *)after, sizeof(after)));
    assert(after[1].hit == 1 && after[1].distance == 2 && after[1].user == 0x123456);
    assert(after[2].hit == 2);
    puts("PASS submitted BLAS survives dropped TLAS rebuild");
    // Record a TLAS rebuild in encA and a query in encB before submitting either.
    // Submitting encA invalidates encB's stale BLAS residency snapshot.
    uint64_t encA = sgl_host_encoder_new(host);
    uint64_t encB = sgl_host_encoder_new(host);
    sgl_build_accel(encA, NULL, 0, NULL, 0, NULL, 0, tlas, NULL, 0, NULL, 0, NULL, 0);
    dispatch(encB, pipe, group, 0, 3);
    assert(sgl_host_encoder_submit(host, encA));
    assert(!sgl_host_encoder_submit(host, encB));
    assert(sgl_host_gpu_error(host));
    sgl_host_gpu_clear_error(host);
    puts("PASS stale cross-encoder TLAS residency rejected before submit");
    sgl_release(13, tlas);
    sgl_release(7, group);
    sgl_release(9, pipe);
    sgl_release(6, layout);
    sgl_release(1, dst);
    sgl_release(1, readback);
    puts("PASS compacted BLAS, transformed instances, distances, masks, user IDs and empty TLAS");
}

static void metalFX(void) {
    enum { In = 64, Out = 128, Pitch = Out * 8 };
    uint64_t scaler = sgl_metalfx_create(device, In, In, Out, Out, 5, 6, 11, 5);
    assert(scaler);
    uint64_t color = sgl_texture(device, In, In, 1, 5, 1, 20);
    uint64_t depth = sgl_texture(device, In, In, 1, 6, 1, 20);
    uint64_t motion = sgl_texture(device, In, In, 1, 11, 1, 20);
    uint64_t out = sgl_texture(device, Out, Out, 1, 5, 1, 31);
    uint64_t readback = sgl_buffer(device, Pitch * Out, 9);
    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t views[] = {sgl_view(color, 0, 1), sgl_view(motion, 0, 1)}, z = sgl_view(depth, 0, 1);
    uint32_t ops[] = {0,1,0,1}, zops[] = {0,1,0};
    float colors[] = {0.75,0.25,0.125,1, 0,0,0,0};
    uint64_t pass = sgl_begin_render_3d(enc, views, 2, NULL, 0, ops, 4, colors, 8, z, zops, 3, 0.5, 0, 0, 0, 0);
    assert(pass);
    sgl_end(pass);
    sgl_clear_buffer(enc, readback, 0, Pitch * Out);
    id<MTLCommandBuffer> command = SGL_OBJECT(SglEncoder *, enc)->command;
    assert(sgl_metalfx_encode(enc, scaler, color, depth, motion, out, 0, 0, -In, -In, 1));
    id<MTLFXTemporalScaler> fx = SGL_OBJECT(id<MTLFXTemporalScaler>, scaler);
    assert(fx && !fx.colorTexture && !fx.depthTexture && !fx.motionTexture && !fx.outputTexture);
    assert(SGL_OBJECT(SglEncoder *, enc)->command == command);
    sgl_copy_texture_to_buffer(enc, out, 0, 0, 0, 0, Out, Out, readback, 0, Pitch, Out);
    assert(sgl_host_encoder_submit(host, enc));
    __fp16 pixels[Out][Out][4];
    assert(sgl_host_read_buffer(host, readback, sizeof(pixels), (uint8_t *)pixels, sizeof(pixels)));
    for (unsigned i = 16; i < Out; i += 32) {
        const __fp16 *p = pixels[i][i];
        assert(p[0] > p[1] && p[1] > p[2] && p[2] > 0);
    }
    sgl_release(14, scaler);
    sgl_release(3, views[0]);
    sgl_release(3, views[1]);
    sgl_release(3, z);
    sgl_release(4, color);
    sgl_release(4, motion);
    sgl_release(4, depth);
    sgl_release(4, out);
    sgl_release(1, readback);
    puts("PASS MetalFX 64x64 to 128x128 on the original command buffer");
}

int main(void) {
    @autoreleasepool {
        host = sgl_host_gpu_open_headless();
        device = sgl_host_gpu_device(host);
        queue = sgl_host_gpu_queue(host);
        assert(host && device && queue);
        rayMaps();
        rays();
        metalFX();
        assert(!sgl_host_gpu_error(host));
        sgl_host_gpu_close(host);
    }
}
