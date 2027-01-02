// SPDX-License-Identifier: MIT OR Apache-2.0
// Run from the repository root after tools/metal/build.sh.
#import "metal_internal.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../diagnostic_readback_test.h"

#define TEXT(s) (const uint8_t *)(s), sizeof(s) - 1
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static uint64_t host, device, queue;
enum { CopySrc = 4, CopyDst = 8, Vertex = 32, Uniform = 64, Storage = 128, Readback = 9, Target = 17 };

// The driver can return the same state even for repeated creation calls.
@interface DepthRecorder : NSObject {
  @public
    id<MTLDevice> gpu;
    unsigned creations;
}
@end
@implementation DepthRecorder
- (id)forwardingTargetForSelector:(SEL)selector { return gpu; }
- (id<MTLDepthStencilState>)newDepthStencilStateWithDescriptor:(MTLDepthStencilDescriptor *)desc {
    creations++;
    return [gpu newDepthStencilStateWithDescriptor:desc];
}
@end

// Count sends at the Metal boundary. Actual pipeline construction supplies
// the binding plans, size metadata and depth states under test.
@interface BindingRecorder : NSObject {
  @public
    unsigned buffers[4], sizes[8], raster, draws;
}
@end
@implementation BindingRecorder
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state {}
- (void)setComputePipelineState:(id<MTLComputePipelineState>)state {}
- (void)setDepthStencilState:(id<MTLDepthStencilState>)state { raster++; }
- (void)setCullMode:(MTLCullMode)mode { raster++; }
- (void)setFrontFacingWinding:(MTLWinding)winding { raster++; }
- (void)setDepthClipMode:(MTLDepthClipMode)mode { raster++; }
- (void)setDepthBias:(float)bias slopeScale:(float)slope clamp:(float)clamp { raster++; }
- (void)setFragmentBuffer:(SglBuffer)b offset:(NSUInteger)o atIndex:(NSUInteger)i { buffers[i]++; }
- (void)setBuffer:(SglBuffer)b offset:(NSUInteger)o atIndex:(NSUInteger)i { buffers[i]++; }
- (void)setFragmentBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i { sizes[i]++; }
- (void)setBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i { sizes[i]++; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)v vertexCount:(NSUInteger)n { draws++; }
- (void)dispatchThreadgroups:(MTLSize)n threadsPerThreadgroup:(MTLSize)threads { draws++; }
@end

static void pipelineSwitches(void) {
    static const char source[] =
        "//sgl:msl\n//sgl:sizes fs 4 0:0\n//sgl:sizes cs 4 0:0\n//sgl:sizes alt 5 0:0\n"
        "#include <metal_stdlib>\nusing namespace metal;\n"
        "vertex float4 vs() { return float4(0); }\n"
        "fragment float4 fs(constant uint &s [[buffer(4)]]) { return float4(s); }\n"
        "kernel void cs(constant uint &s [[buffer(4)]]) {}\n"
        "kernel void alt(constant uint &s [[buffer(5)]]) {}\n";
    uint64_t shader = sgl_shader(device, TEXT(source));
    uint64_t buffer = sgl_buffer(device, 64, Storage | Uniform);
    uint64_t layouts[4], groups[4];
    for (unsigned i = 0; i < COUNT(layouts); i++) {
        layouts[i] = sgl_layout(device, (uint32_t[]){i, 6, i ? 1 : 2}, 3);
        groups[i] = sgl_group(device, layouts[i], (uint64_t[]){i, 1, buffer}, 3);
        assert(groups[i]);
    }
    uint64_t material = sgl_group(device, layouts[2], (uint64_t[]){2, 1, buffer}, 3);
    uint32_t target[] = {1, 0, 15}, state[10] = {1, 0, 0, 0, 6, 1, 1};
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    DepthRecorder *counter = [DepthRecorder new];
    counter->gpu = d->metal;
    d->metal = (id)counter;
    uint64_t render[3];
    for (unsigned i = 0; i < COUNT(render); i++) {
        state[2] = i == 2 ? 2 : 0;
        state[5] = i != 2;
        render[i] = sgl_pipeline_3d(device, shader, layouts, 3, TEXT("vs"), TEXT("fs"), target, 3,
                                    state, 10, NULL, 0, NULL, 0);
        assert(render[i]);
    }
    d->metal = counter->gpu;
    assert(counter->creations == 2);
    assert(SGL_OBJECT(SglRenderPipeline *, render[0])->depth == SGL_OBJECT(SglRenderPipeline *, render[1])->depth);
    assert(SGL_OBJECT(SglRenderPipeline *, render[0])->depth != SGL_OBJECT(SglRenderPipeline *, render[2])->depth);
    SglEncoder *e = [SglEncoder new];
    e->device = SGL_OBJECT(SglDevice *, device);
    BindingRecorder *r = [BindingRecorder new];
    e->render.metal = (id)r;
    e->render.bound.recorder = e;
    uint64_t pass = (uintptr_t)&e->render;
    sgl_set_pipeline(pass, render[0]);
    for (unsigned i = 0; i < 3; i++)
        sgl_set_group(pass, i, groups[i]);
    sgl_draw_vertices(pass, 0, 3);
    assert(r->raster == 5 && r->sizes[4] == 1 && r->buffers[0] == 1);
    sgl_set_group(pass, 2, material);
    sgl_draw_vertices(pass, 0, 3);
    assert(r->sizes[4] == 1 && r->buffers[2] == 2);
    sgl_set_pipeline(pass, render[1]);
    sgl_draw_vertices(pass, 0, 3);
    assert(r->buffers[0] == 1 && r->buffers[1] == 1 && r->buffers[2] == 2);
    assert(r->raster == 5);
    sgl_set_pipeline(pass, render[2]);
    sgl_draw_vertices(pass, 0, 3);
    assert(r->raster == 7);
    sgl_set_group(pass, 2, groups[3]);
    sgl_draw_vertices(pass, 0, 3);
    assert(sgl_host_gpu_error(host) && r->draws == 4);
    sgl_host_gpu_clear_error(host);

    // Like the outline pass, construct the pipeline's layout independently
    // from the group. Only slot 1 changes its binding number.
    uint64_t equivalent = sgl_layout_ex(device, (uint32_t[]){0, 6, 2, 0}, 4);
    assert(equivalent && equivalent != layouts[0]);
    uint64_t changed[] = {equivalent, layouts[3], layouts[2]};
    uint64_t compute[] = {
        sgl_compute_pipeline_ex(device, shader, layouts, 3, TEXT("cs"), TEXT("")),
        sgl_compute_pipeline_ex(device, shader, changed, 3, TEXT("cs"), TEXT("")),
        sgl_compute_pipeline_ex(device, shader, changed, 3, TEXT("alt"), TEXT(""))};
    assert(compute[0] && compute[1] && compute[2]);
    BindingRecorder *c = [BindingRecorder new];
    e->compute.metal = (id)c;
    e->compute.bound.recorder = e;
    pass = (uintptr_t)&e->compute;
    sgl_set_compute_pipeline(pass, compute[0]);
    for (unsigned i = 0; i < 3; i++)
        sgl_set_compute_group(pass, i, groups[i]);
    sgl_dispatch(pass, 1, 1, 1);
    sgl_set_compute_pipeline(pass, compute[1]);
    sgl_set_compute_group(pass, 1, groups[3]);
    sgl_dispatch(pass, 1, 1, 1);
    assert(!sgl_host_gpu_error(host) && c->draws == 2);
    assert(c->buffers[0] == 1 && c->buffers[1] == 2 && c->buffers[2] == 2);
    assert(c->sizes[4] == 1);
    sgl_set_compute_pipeline(pass, compute[2]);
    sgl_dispatch(pass, 1, 1, 1);
    assert(c->buffers[0] == 1 && c->sizes[5] == 1);
    sgl_set_compute_pipeline(pass, compute[0]);
    sgl_dispatch(pass, 1, 1, 1);
    assert(sgl_host_gpu_error(host) && c->draws == 3);
    sgl_host_gpu_clear_error(host);
    for (unsigned i = 0; i < COUNT(render); i++) {
        sgl_release(8, render[i]);
        sgl_release(9, compute[i]);
    }
    for (unsigned i = 0; i < COUNT(layouts); i++) {
        sgl_release(7, groups[i]);
        sgl_release(6, layouts[i]);
    }
    sgl_release(6, equivalent);
    sgl_release(7, material);
    sgl_release(5, shader);
    sgl_release(1, buffer);
    puts("PASS pipeline prefix, size slots, layout rejection and raster changes");
}

static void uploadBurst(void) {
    enum { MiB = 1024 * 1024 };
    SglQueue *q = SGL_OBJECT(SglQueue *, queue);
    uint64_t dst = sgl_buffer(device, 2 * MiB, CopyDst | Storage);
    assert(SGL_OBJECT(SglBuffer, dst).storageMode == MTLStorageModePrivate);
    NSMutableData *data = [NSMutableData dataWithLength:2 * MiB];
    for (unsigned i = 0; i < 5; i++)
        sgl_write(queue, dst, data.bytes, MiB);
    sgl_write(queue, dst, data.bytes, 2 * MiB);
    assert(q->pages.count >= 6);
    NSArray *burst = [q->pages copy];
    sgl_host_gpu_poll(host, 1);
    uint8_t first[20] = {1}, second[4] = {42};
    sgl_write(queue, dst, first, sizeof(first));
    sgl_write_offset(queue, dst, 20, second, sizeof(second));
    SglBuffer staging = [(id)q->current valueForKey:@"buffer"];
    assert(((uint8_t *)staging.contents)[32] == 42);
    assert(q->pages.count <= 3);
    for (id page in burst) {
        if (page != (id)q->current)
            assert(![page valueForKey:@"owner"]);
        if ([q->pages containsObject:page])
            assert([(SglBuffer)[page valueForKey:@"buffer"] length] <= MiB);
    }
    uint8_t bytes[24];
    assert(sgl_host_read_buffer(host, dst, sizeof(bytes), bytes, sizeof(bytes)));
    assert(!memcmp(bytes, first, 20) && !memcmp(bytes + 20, second, 4));
    sgl_release(1, dst);
    puts("PASS private upload destination, aligned small blits and idle page trimming");
}

static void headlessFrames(void) {
    uint64_t src = sgl_buffer(device, 4, CopySrc | CopyDst), dst = sgl_buffer(device, 400, Readback);
    for (uint32_t i = 0; i < 100; i++) {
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
    for (unsigned i = 0; i < COUNT(values); i++)
        assert(values[i] == i);
    sgl_release(1, src);
    sgl_release(1, dst);
    puts("PASS 100 headless frames without an outer autorelease pool");
}

static void transfers(void) {
    uint64_t bc = sgl_texture_ex(device, 4, 4, 1, 3, 24, 1, 3);
    uint64_t depth = sgl_texture(device, 1, 1, 1, 23, 1, 19);
    uint64_t dst = sgl_buffer(device, 256, Readback);
    assert(bc && depth && dst);
    uint8_t block[16] = {64,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15}, result[16];
    sgl_write_texture_3d(queue, bc, 0, 0, 0, 2, 4, 4, 1, 16, 1, block, sizeof(block));
    uint64_t enc = sgl_host_encoder_new(host);
    sgl_copy_texture_to_buffer(enc, bc, 2, 0, 0, 0, 4, 4, dst, 0, 256, 1);
    assert(sgl_host_encoder_submit(host, enc));
    assert(sgl_host_read_buffer(host, dst, sizeof(result), result, sizeof(result)));
    assert(!memcmp(result, block, sizeof(result)));
    // A rejected upload must leave the idle queue alone. A rejected
    // download must preserve the previous payload in the destination.
    sgl_write_texture(queue, depth, 0, 0, 0, 1, 1, 8, block, 8);
    assert(!SGL_OBJECT(SglQueue *, queue)->uploads);
    enc = sgl_host_encoder_new(host);
    sgl_copy_texture_to_buffer(enc, depth, 0, 0, 0, 0, 1, 1, dst, 0, 256, 1);
    assert(sgl_host_encoder_submit(host, enc));
    assert(sgl_host_read_buffer(host, dst, sizeof(result), result, sizeof(result)));
    assert(!memcmp(result, block, sizeof(result)));
    sgl_release(1, dst);
    sgl_release(4, bc);
    sgl_release(4, depth);
    puts("PASS 1x1 BC7 tail mip and combined depth/stencil transfer rejection");
}

static void trackedSubmission(void) {
    // Hold the GPU until the in-flight count is observed, even on a fast queue.
    id<MTLSharedEvent> gate = [SGL_OBJECT(SglDevice *, device)->metal newSharedEvent];
    assert(gate);
    uint64_t enc = sgl_host_encoder_new(host);
    id<MTLCommandBuffer> command = SGL_OBJECT(SglEncoder *, enc)->command;
    [command encodeWaitForEvent:gate value:1];
    assert(sgl_host_encoder_submit_tracked(host, enc));
    assert(sgl_host_queue_in_flight(host) == 1);
    assert(SGL_OBJECT(SglQueue *, queue)->last == command); // No trailing marker.
    gate.signaledValue = 1;
    sgl_host_gpu_poll(host, 1);
    assert(!sgl_host_queue_in_flight(host) && !sgl_host_gpu_error(host));
    puts("PASS tracked submission without a queue marker");
}

static void ordering(void) {
    uint64_t input = sgl_buffer(device, 16, CopySrc | CopyDst);
    uint64_t result = sgl_buffer(device, 32, Readback);
    const float data[][4] = {{1, 2, 3, 4}, {5, 6, 7, 8}};
    // The first upload must survive a discarded encoder.
    sgl_rows(queue, input, &data[0], 1);
    sgl_host_encoder_drop(sgl_host_encoder_new(host));
    uint64_t enc = sgl_host_encoder_new(host);
    sgl_copy_buffer(enc, input, 0, result, 0, 16);
    assert(sgl_host_encoder_submit(host, enc));
    assert(sgl_host_queue_track(host));

    // A write issued after recording the copy must still run before it.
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
    puts("PASS queued writes across two frames");
}

static void checkPixels(uint64_t readback, const uint8_t *expected, size_t count) {
    uint8_t data[2 * 256 * 4];
    size_t len = count * 256 * 4;
    assert(sgl_host_read_buffer(host, readback, len, data, sizeof(data)));
    for (unsigned i = 0; i < count; i++)
        for (unsigned y = 0; y < 4; y++)
            for (unsigned x = 0; x < 4; x++) {
                const uint8_t *pixel = data + (i * 4 + y) * 256 + x * 4;
                if (memcmp(pixel, expected + i * 4, 4)) {
                    fprintf(stderr, "attachment %u pixel %u,%u = %u %u %u %u\n", i, x, y, pixel[0], pixel[1],
                            pixel[2], pixel[3]);
                    abort();
                }
            }
}

static void render(void) {
    // Slang assigns register b30 to the vertex-stream slot before compaction.
    // The depth after rgb occupies byte 12, including inside a nested record.
    static const char source[] =
        "//sgl:slang metal\n"
        "struct Tint { float3 rgb; float z; };\n"
        "struct Params { Tint tint; };\n"
        "[[vk::binding(7,0)]] ConstantBuffer<Params> params : register(b30);\n"
        "[shader(\"vertex\")] float4 vs(float2 pos : POSITION) : SV_Position {\n"
        "    return float4(pos,params.tint.z,1);\n"
        "}\n"
        "struct Colors { float4 a : SV_Target0; float4 b : SV_Target2; };\n"
        "[shader(\"fragment\")] Colors fs() {\n"
        "    float3 rgb = params.tint.rgb;\n"
        "    return {float4(rgb,1),float4(rgb.yzx,1)};\n"
        "}";
    uint32_t words[] = {7, 3, 28, 0};
    uint64_t layout = sgl_layout_ex(device, words, COUNT(words));
    uint64_t uniform = sgl_buffer(device, 768, Uniform | CopyDst);
    const float colors[][4] = {{1, 0, 0, 0.25}, {0, 1, 0, 0.75}};
    sgl_write_offset(queue, uniform, 512, (const uint8_t *)colors[0], 16);
    sgl_write_offset(queue, uniform, 256, (const uint8_t *)colors[1], 16);
    uint64_t bindings[] = {7, 1, uniform, 256, 16};
    uint64_t group = sgl_group_ex(device, layout, bindings, COUNT(bindings));
    sgl_release(1, uniform);
    uint64_t shader = sgl_shader(device, TEXT(source));
    uint32_t targets[] = {1, 2, 15, 0, 0, 0, 1, 0, 15};
    uint32_t state[] = {1, 0, 0, 0, 6, 1, 4, 0, 0, 0};
    uint32_t attrs[] = {0, 8, 0, 0, 0, 1};
    uint64_t pipe = sgl_pipeline_3d(device, shader, &layout, 1, TEXT("vs"), TEXT("fs"), targets, COUNT(targets),
                                    state, COUNT(state), NULL, 0, attrs, COUNT(attrs));
    assert(pipe && group);
    sgl_release(5, shader);
    sgl_release(6, layout);
    float positions[] = {-1, -1, 3, -1, -1, 3};
    uint64_t vertex = sgl_buffer(device, sizeof(positions), Vertex | CopyDst);
    sgl_write(queue, vertex, (const uint8_t *)positions, sizeof(positions));
    uint64_t textures[] = {sgl_texture(device, 4, 4, 1, 1, 1, Target),
                           sgl_texture(device, 4, 4, 1, 1, 1, Target)};
    uint64_t views[] = {sgl_view(textures[0], 0, 1), 0, sgl_view(textures[1], 0, 1)};
    uint64_t depth = sgl_texture(device, 4, 4, 1, 6, 1, 16), z = sgl_view(depth, 0, 1);
    sgl_release(4, depth);
    uint64_t readback = sgl_buffer(device, 2048, Readback);
    uint64_t enc = sgl_host_encoder_new(host);
    uint32_t ops[] = {0, 1, 0, 0, 0, 1}, zops[] = {0, 0, 0};
    float clear[12] = {0, 0, 1, 0};
    uint64_t pass = sgl_begin(enc, views[0], 0, 0, 0, 1, 0, 0, 0);
    assert(pass);
    // Base 256 plus offset reaches the end, leaving no room for the uniform.
    uint32_t offset = 512;
    sgl_set_group_dynamic(pass, 0, group, &offset, 1);
    sgl_end(pass);
    assert(!sgl_host_encoder_submit_tracked(host, enc) && sgl_host_gpu_error(host));
    assert(!sgl_host_queue_in_flight(host));
    sgl_host_gpu_clear_error(host);
    enc = sgl_host_encoder_new(host);
    pass = sgl_begin_render_3d(enc, views, 3, NULL, 0, ops, 6, clear, 12, z, zops, 3, 1, 0, 0, 0, 0);
    assert(pass);
    sgl_vertex(pass, 0, vertex);
    offset = 256;
    sgl_set_group_dynamic(pass, 0, group, &offset, 1);
    sgl_set_pipeline(pass, pipe);
    sgl_release(8, pipe);
    sgl_draw_vertices(pass, 0, 3);
    // Green is behind red. A missing depth write or compare changes both targets.
    offset = 0;
    sgl_set_group_dynamic(pass, 0, group, &offset, 1);
    sgl_release(7, group);
    sgl_draw(pass, 0, 3, 1, 0);
    sgl_end(pass);
    for (unsigned i = 0; i < 2; i++) {
        sgl_copy_texture_to_buffer(enc, textures[i], 0, 0, 0, 0, 4, 4, readback, 1024 * i, 256, 4);
        sgl_release(3, views[i * 2]);
        sgl_release(4, textures[i]);
    }
    sgl_release(3, z);
    sgl_release(1, vertex);
    assert(sgl_host_encoder_submit(host, enc));
    checkPixels(readback, (const uint8_t[]){255, 0, 255, 255, 0, 0, 255, 255}, 2);
    sgl_release(1, readback);
    puts("PASS MRT, dynamic uniform bounds, vertex stream, blend and depth");
}

static void offlineWorkgroup(void) {
    // Leading blank line, tab separator, and prefix-colliding entry before `grid`.
    static const char source[] =
        "//sgl:msl\n\n//sgl:workgroup\tgrid_extra\t8 8 1\n//sgl:workgroup\tgrid 4 3 2\n"
        "#include <metal_stdlib>\nusing namespace metal;\n"
        "kernel void grid_extra() {}\n"
        "kernel void grid(device uint *out [[buffer(0)]], uint3 p [[thread_position_in_grid]],"
        "                 uint3 size [[threads_per_grid]]) {"
        "if (all(p == 0)) { out[0] = size.x; out[1] = size.y; out[2] = size.z; } }";
    uint64_t shader = sgl_shader(device, TEXT(source));
    uint64_t layout = sgl_layout_ex(device, (uint32_t[]){0, 4, 8, 0}, 4);
    assert(!sgl_shader(device, TEXT("[shader(\"compute\")][numthreads(1,1,1)] void grid() {}")));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, TEXT("grid"), TEXT(""));
    uint64_t output = sgl_buffer(device, 12, Storage | CopySrc);
    uint64_t group = sgl_group(device, layout, (uint64_t[]){0, 1, output}, 3);
    assert(pipe && group);
    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t pass = sgl_begin_compute(enc, 0, 0, 0);
    sgl_set_compute_pipeline(pass, pipe);
    sgl_set_compute_group(pass, 0, group);
    sgl_dispatch(pass, 2, 3, 5);
    sgl_end_compute(pass);
    assert(sgl_host_encoder_submit(host, enc));
    uint32_t grid[3];
    assert(sgl_host_read_buffer(host, output, sizeof(grid), (uint8_t *)grid, sizeof(grid)));
    assert(grid[0] == 8 && grid[1] == 9 && grid[2] == 10);
    // Reject malformed and overflowing workgroup declarations.
    static const char *bad[] = {
        "//sgl:msl\n//sgl:workgroup grid 8+8+1\n#include <metal_stdlib>\nkernel void grid() {}",
        "//sgl:msl\n//sgl:workgroup grid 0 1 1\n#include <metal_stdlib>\nkernel void grid() {}",
        "//sgl:msl\n//sgl:workgroup grid 4194304 4194304 1048576\n#include <metal_stdlib>\nkernel void grid() {}",
    };
    for (size_t i = 0; i < COUNT(bad); i++) {
        uint64_t bs = sgl_shader(device, (const uint8_t *)bad[i], strlen(bad[i]));
        assert(!sgl_compute_pipeline(device, bs, 0, 0, TEXT("grid"), TEXT("")));
        sgl_host_gpu_clear_error(host);
        sgl_release(5, bs);
    }
    sgl_release(7, group);
    sgl_release(1, output);
    sgl_release(9, pipe);
    sgl_release(6, layout);
    sgl_release(5, shader);
    puts("PASS offline MSL per-entry 3D dispatch");
}

static void offlineSizes(void) {
    static const char source[] =
        "//sgl:msl\n//sgl:workgroup lengths 1 1 1\n//sgl:sizes lengths_extra 4 0:7\n"
        "//sgl:sizes\tlengths 3 1:0\t0:7\n"
        "#include <metal_stdlib>\nusing namespace metal;\n"
        "kernel void lengths(device uint2 *out [[buffer(0)]], constant uint *sizes [[buffer(3)]])"
        "{ *out = uint2(sizes[0], sizes[1]); }";
    uint64_t shader = sgl_shader(device, TEXT(source));
    uint64_t a = sgl_layout_ex(device, (uint32_t[]){3, 4, 8, 0, 7, 4, 2, 0}, 8);
    uint64_t b = sgl_layout_ex(device, (uint32_t[]){0, 4, 2, 0}, 4);
    uint64_t pipe = sgl_compute_pipeline(device, shader, a, b, TEXT("lengths"), TEXT(""));
    uint64_t output = sgl_buffer(device, 8, Storage | CopySrc);
    assert(pipe && output);
    for (unsigned i = 1; i <= 2; i++) {
        uint64_t x = sgl_buffer(device, 28 * i, Storage), y = sgl_buffer(device, 100 / i, Storage);
        uint64_t g0 = sgl_group(device, a, (uint64_t[]){3, 1, output, 7, 1, x}, 6);
        uint64_t g1 = sgl_group(device, b, (uint64_t[]){0, 1, y}, 3);
        assert(g0 && g1);
        uint64_t enc = sgl_host_encoder_new(host);
        uint64_t pass = sgl_begin_compute(enc, 0, 0, 0);
        sgl_set_compute_pipeline(pass, pipe);
        sgl_set_compute_group(pass, 0, g0);
        sgl_set_compute_group(pass, 1, g1);
        sgl_dispatch(pass, 1, 1, 1);
        sgl_end_compute(pass);
        assert(sgl_host_encoder_submit(host, enc));
        uint32_t result[2];
        assert(sgl_host_read_buffer(host, output, sizeof(result), (uint8_t *)result, sizeof(result)));
        assert(result[0] == 100 / i && result[1] == 28 * i);
        printf("PASS offline MSL sizes %u %u bytes\n", result[0], result[1]);
        sgl_release(7, g0);
        sgl_release(7, g1);
        sgl_release(1, x);
        sgl_release(1, y);
    }
    uint64_t mixed = sgl_layout_ex(device, (uint32_t[]){0, 4, 2, 0, 1, 2, 2, 0}, 8);
    assert(mixed);
    const char *bad[] = {"3", "3 0:", "3 0: 7", "3 +0:7", "3 0:7x", "3 0:7\v1:0", "31 0:7",
                         "3 2:0", "3 0:1", "3 1:1", "2 0:7",
                         ("3 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7"
                         " 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7 0:7"),
                         "18446744073709551616 0:7", "3 0:7\n//sgl:sizes f 4 1:0"};
    for (unsigned i = 0; i < COUNT(bad); i++) {
        char code[256];
        int len = snprintf(code, sizeof(code), "//sgl:msl\n//sgl:sizes f %s\n#include <metal_stdlib>\nkernel void f() {}", bad[i]);
        uint64_t invalid = sgl_shader(device, (const uint8_t *)code, len);
        assert(invalid && !sgl_compute_pipeline(device, invalid, a, mixed, TEXT("f"), TEXT("")));
        sgl_host_gpu_clear_error(host);
        sgl_release(5, invalid);
    }
    sgl_release(6, mixed);
    printf("PASS rejected %zu invalid offline MSL sizes headers\n", COUNT(bad));
    sgl_release(1, output);
    sgl_release(9, pipe);
    sgl_release(6, a);
    sgl_release(6, b);
    sgl_release(5, shader);
}

static void traceStorage(void) {
    // A game kernel may call its local thread ID grid. Both records and
    // standalone triples use std430, including a scalar at byte 12.
    static const char source[] =
        "//sgl:slang metal\n"
        "struct Row { float3 color; float gain; float3 taps[2]; float2x3 basis; };\n"
        "[[vk::binding(0,3)]] StructuredBuffer<Row> rows;\n"
        "[[vk::binding(1,3)]] StructuredBuffer<float3> vectors;\n"
        "[[vk::binding(2,3)]] RWStructuredBuffer<float3> results;\n"
        "void store(uint i, uint lane) {\n"
        " let r = rows[i/2];\n"
        " results[i] = float3(lane, r.taps[1].y*r.gain, r.basis[1][2]+vectors[1].x);\n"
        "}\n"
        "[shader(\"compute\")][numthreads(2,1,1)]\n"
        "void trace(uint3 id:SV_DispatchThreadID, uint3 grid:SV_GroupThreadID) { store(id.x,grid.x); }";
    uint32_t words[] = {0,4,2,0, 1,4,2,0, 2,4,8,0};
    uint64_t empty = sgl_layout_ex(device, NULL, 0), layout = sgl_layout_ex(device, words, COUNT(words));
    uint64_t layouts[] = {empty, empty, empty, layout};
    uint64_t shader = sgl_shader(device, TEXT(source));
    uint64_t pipe = sgl_compute_pipeline_ex(device, shader, layouts, COUNT(layouts), TEXT("trace"), TEXT(""));
    const float rows[][4] = {
        {1,2,3,4}, {5}, {0,6}, {0}, {0,0,7},
        {8,9,10,11}, {12}, {0,13}, {0}, {0,0,14},
    };
    float result[4][4];
    uint64_t input = sgl_buffer(device, sizeof(rows), Storage | CopyDst);
    uint64_t output = sgl_buffer(device, sizeof(result), Storage | CopySrc);
    sgl_write(queue, input, (const uint8_t *)rows, sizeof(rows));
    uint64_t bindings[] = {0,1,input, 1,1,input, 2,1,output};
    uint64_t group = sgl_group(device, layout, bindings, COUNT(bindings));
    assert(pipe && group);
    uint64_t enc = sgl_host_encoder_new(host), pass = sgl_begin_compute(enc, 0, 0, 0);
    sgl_set_compute_pipeline(pass, pipe);
    sgl_set_compute_group(pass, 3, group);
    sgl_dispatch(pass, 2, 1, 1);
    sgl_end_compute(pass);
    assert(sgl_host_encoder_submit(host, enc));
    assert(sgl_host_read_buffer(host, output, sizeof(result), (uint8_t *)result, sizeof(result)));
    for (unsigned i = 0; i < COUNT(result); ++i) {
        assert(result[i][0] == i % 2);
        assert(result[i][1] == (i < 2 ? 24 : 143));
        assert(result[i][2] == (i < 2 ? 12 : 19));
    }
    sgl_release(7, group);
    sgl_release(1, input);
    sgl_release(1, output);
    sgl_release(9, pipe);
    sgl_release(5, shader);
    sgl_release(6, layout);
    sgl_release(6, empty);
    puts("PASS trace local IDs, float3 storage strides, record fields, arrays and matrices");
}

// Metal does not deterministically return the sentinel on empty passes.
// Substitute only the resolved data, after a real sampled command completes.
@interface CounterError : NSObject
@end
@implementation CounterError
- (NSData *)resolveCounterRange:(NSRange)range {
    assert(range.location == 0 && range.length == 2);
    MTLCounterResultTimestamp samples[] = {{MTLCounterErrorValue}, {123}};
    return [NSData dataWithBytes:samples length:sizeof(samples)];
}
@end

static void waitOldestTiming(void) {
    assert(sgl_host_timing_init(host, 2));
    assert(!sgl_host_timing_wait(host));
    id<MTLSharedEvent> gate = [SGL_OBJECT(SglDevice *, device)->metal newSharedEvent];
    assert(gate);
    uint32_t slots[2];
    for (unsigned i = 0; i < 2; i++) {
        uint64_t query = sgl_host_timing_acquire(host, &slots[i]);
        assert(query);
        uint64_t enc = sgl_host_encoder_new(host);
        if (i == 1)
            [SGL_OBJECT(SglEncoder *, enc)->command encodeWaitForEvent:gate value:1];
        sgl_end_compute(sgl_begin_compute(enc, query, 0, 1));
        assert(sgl_host_encoder_submit(host, enc));
        sgl_host_timing_mark_submitted(host, slots[i], 2);
    }
    // Release the second command even if a regression waits for the whole queue.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        if (!gate.signaledValue) gate.signaledValue = 1;
    });
    uint32_t slot;
    uint64_t ticks[2];
    assert(sgl_host_timing_wait(host) && !gate.signaledValue);
    assert(sgl_host_timing_read(host, &slot, ticks, 2) == 2 && slot == slots[0]);
    assert(!sgl_host_timing_read(host, &slot, ticks, 2));
    gate.signaledValue = 1;
    assert(sgl_host_timing_wait(host));
    assert(sgl_host_timing_read(host, &slot, ticks, 2) == 2 && slot == slots[1]);
    assert(!sgl_host_timing_busy(host));
    puts("PASS wait for oldest timing while later submission is blocked");
}

static void computeAndTiming(void) {
    static const char source[] =
        "//sgl:slang metal\n"
        "//sgl:sizes cs 0:1\n"
        "[[vk::binding(0,7)]] StructuredBuffer<uint> sizes;\n"
        "[[vk::binding(1,7)]] StructuredBuffer<uint> input_sizes;\n"
        "#ifndef WIDTH\n"
        "#define WIDTH 4\n"
        "#endif\n"
        "groupshared uint shared_values[8];\n"
        "[[vk::binding(9,0)]] StructuredBuffer<uint> input;\n"
        "[[vk::binding(1,0)]] RWStructuredBuffer<uint> result;\n"
        "[shader(\"compute\")][numthreads(WIDTH,1,1)] void cs(uint i:SV_GroupIndex) {\n"
        " shared_values[i]=input[i]; GroupMemoryBarrierWithGroupSync();\n"
        " let total=WaveActiveSum(uint(half(shared_values[7-i])));\n"
        " if(i==0){ result[0]=input_sizes[9]/4; result[1]=sizes[0]/4; result[2]=total; } }";
    uint32_t words[] = {9, 4, 2, 0, 1, 4, 8, 0};
    uint64_t layout = sgl_layout_ex(device, words, COUNT(words));
    uint64_t shader = sgl_shader(device, TEXT(source));
    uint64_t pipe = sgl_compute_pipeline(device, shader, layout, 0, TEXT("cs"), TEXT("WIDTH=8"));
    assert(pipe);
    uint64_t input = sgl_buffer(device, 128, Storage | CopyDst);
    uint64_t output = sgl_buffer(device, 64, Storage | CopySrc);
    uint32_t values[] = {1, 2, 3, 4, 5, 6, 7, 8};
    sgl_write(queue, input, (const uint8_t *)values, sizeof(values));
    uint64_t bindings[] = {1, 1, output, 0, 12, 9, 1, input, 0, 32};
    uint64_t group = sgl_group_ex(device, layout, bindings, COUNT(bindings));
    assert(group);
    sgl_release(1, input);
    sgl_release(6, layout);
    sgl_release(5, shader);
    assert(sgl_host_timing_init(host, 2));
    for (unsigned i = 0; i < 4; i++) {
        uint32_t slot;
        uint64_t query = sgl_host_timing_acquire(host, &slot);
        assert(query && slot == i);
        uint64_t enc = sgl_host_encoder_new(host);
        uint64_t pass = sgl_begin_compute(enc, query, 0, 1);
        assert(pass);
        sgl_set_compute_pipeline(pass, pipe);
        sgl_set_compute_group(pass, 0, group);
        sgl_dispatch(pass, 1, 1, 1);
        sgl_end_compute(pass);
        assert(sgl_host_encoder_submit(host, enc));
        sgl_host_timing_mark_submitted(host, slot, 2);
    }
    assert(sgl_host_timing_busy(host) == 4 && !sgl_host_timing_acquire(host, NULL));
    uint32_t result[3];
    assert(sgl_host_read_buffer(host, output, sizeof(result), (uint8_t *)result, sizeof(result)));
    assert(result[0] == 8 && result[1] == 3 && result[2] == 36);
    puts("PASS storage lengths, override, subgroups and f16");
    assert(sgl_host_timing_poll(host));
    uint32_t slot;
    for (unsigned i = 0; i < 4; i++) {
        uint64_t ticks[2];
        assert(sgl_host_timing_read(host, &slot, ticks, 2) == 2 && slot == i);
        assert(ticks[0] && ticks[1] != UINT64_MAX && ticks[1] > ticks[0]);
        printf("slot %u: %.0f ns\n", slot, (ticks[1] - ticks[0]) * (double)sgl_host_gpu_timestamp_period(host));
    }
    assert(!sgl_host_timing_busy(host) && sgl_host_timing_acquire(host, &slot) && slot == 0);
    // A dropped attempt followed by a skipped pass must not expose slot 0's old ticks.
    uint64_t abandoned = sgl_host_timing_acquire(host, &slot);
    uint64_t attempt = sgl_host_encoder_new(host);
    sgl_end_compute(sgl_begin_compute(attempt, abandoned, 0, 1));
    sgl_host_encoder_drop(attempt);
    assert(sgl_host_timing_acquire(host, &slot) && slot == 0);
    assert(sgl_host_encoder_submit(host, sgl_host_encoder_new(host)));
    sgl_host_timing_mark_submitted(host, slot, 2);
    sgl_host_gpu_poll(host, 1);
    uint64_t skipped[2];
    assert(sgl_host_timing_read(host, NULL, skipped, 2) == 2);
    assert(!skipped[0] && !skipped[1]);

    // The GPU start/end times come from Metal in seconds independently
    // of the sample counter. Amortize command overhead over many dispatches.
    uint64_t query = sgl_host_timing_acquire(host, &slot);
    uint64_t enc = sgl_host_encoder_new(host);
    id<MTLCommandBuffer> command = SGL_OBJECT(SglEncoder *, enc)->command;
    uint64_t pass = sgl_begin_compute(enc, query, 0, 1);
    sgl_set_compute_pipeline(pass, pipe);
    sgl_set_compute_group(pass, 0, group);
    for (unsigned i = 0; i < 1024; i++)
        sgl_dispatch(pass, 1, 1, 1);
    sgl_end_compute(pass);
    uint64_t start = sgl_host_now_ns();
    assert(sgl_host_encoder_submit(host, enc));
    sgl_host_timing_mark_submitted(host, slot, 2);
    sgl_host_gpu_poll(host, 1);
    uint64_t elapsed = sgl_host_now_ns() - start, samples[2];
    assert(sgl_host_timing_read(host, NULL, samples, 2) == 2);
    double ns = (samples[1] - samples[0]) * (double)sgl_host_gpu_timestamp_period(host);
    double gpu = (command.GPUEndTime - command.GPUStartTime) * 1e9;
    printf("1024 dispatches: %.0f ns counters, %.0f ns command, %llu ns wall\n", ns, gpu, elapsed);
    assert(ns <= elapsed && ns > gpu * 0.5 && ns < gpu * 1.1);
    query = sgl_host_timing_acquire(host, &slot);
    enc = sgl_host_encoder_new(host);
    uint64_t tex = sgl_texture(device, 4, 4, 1, 1, 1, Target);
    uint64_t view = sgl_view(tex, 0, 1);
    pass = sgl_begin(enc, view, 0, 0, 0, 1, query, 0, 1);
    assert(pass);
    sgl_end(pass);
    assert(sgl_host_encoder_submit(host, enc));
    sgl_host_timing_mark_submitted(host, slot, 2);
    sgl_host_gpu_poll(host, 1);
    SGL_OBJECT(SglHost *, host)->ring[slot].samples = (id)[CounterError new];
    assert(sgl_host_timing_read(host, NULL, samples, 2) == 2);
    assert(!samples[0] && samples[1] == 123 && !sgl_host_gpu_error(host));
    sgl_release(3, view);
    sgl_release(4, tex);
    puts("PASS timestamp ring, gaps, unavailable samples and nanosecond conversion");
    sgl_release(7, group);
    sgl_release(1, output);
    sgl_release(9, pipe);
}

static void stencilClear(void) {
    uint64_t tex = sgl_texture(device, 4, 4, 1, 22, 1, Target);
    uint64_t view = sgl_view(tex, 0, 1);
    uint64_t enc = sgl_host_encoder_new(host);
    uint32_t ops[] = {0, 1, 0, 0, 1, 0};
    // Seed via independent stencil ops, then overwrite with shared depth/stencil ops.
    for (unsigned n = 6; n; n -= 3) {
        uint64_t pass = sgl_begin_render_3d(enc, NULL, 0, NULL, 0, NULL, 0, NULL, 0,
                                             view, ops, n, 1, n == 6 ? 11 : 73, 0, 0, 0);
        assert(pass);
        sgl_end(pass);
    }
    id<MTLCommandBuffer> command = SGL_OBJECT(SglEncoder *, enc)->command;
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    id<MTLBuffer> dst = [command.device newBufferWithLength:256 options:MTLResourceStorageModeShared];
    [blit copyFromTexture:SGL_OBJECT(SglTexture, tex) sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(1, 1, 1)
                 toBuffer:dst destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:0];
    [blit endEncoding];
    assert(sgl_host_encoder_submit(host, enc));
    sgl_host_gpu_poll(host, 1);
    assert(*(uint8_t *)dst.contents == 73);
    sgl_release(3, view);
    sgl_release(4, tex);
    puts("PASS shared stencil clear");
}

static void slang(void) {
    static const char source[] = "//sgl:slang\n"
                                 "[shader(\"vertex\")] float4 vs(uint i:SV_VertexID):SV_Position {"
                                 "return float4(float(i&1)*4-1,float(i>>1)*4-1,0,1);}\n"
                                 "struct Tint {float4 color;};\n"
                                 "[[vk::binding(7,1)]] ConstantBuffer<Tint> tint : register(b4);\n"
                                 "[[vk::binding(3,0)]] Texture2D<float4> albedo : register(t6);\n"
                                 "[[vk::binding(5,0)]] SamplerState filt : register(s3);\n"
                                 "[shader(\"fragment\")] float4 fs():SV_Target {"
                                 "return albedo.Sample(filt,float2(1.25,0.5))*tint.color;}";
    assert(sgl_slang_available());
    uint64_t shader = sgl_shader(device, TEXT(source));
    uint64_t l0 = sgl_layout(device, (uint32_t[]){5,2,3, 3,2,5}, 6);
    uint64_t l1 = sgl_layout(device, (uint32_t[]){7,2,1}, 3);
    uint64_t tex = sgl_texture(device, 2, 1, 1, 1, 1, 6);
    uint8_t pixels[] = {200,160,40,255, 0,255,255,255};
    sgl_write_texture(queue, tex, 0, 0, 0, 2, 1, 8, pixels, sizeof(pixels));
    uint64_t sampled = sgl_view(tex, 0, 1), sampler = sgl_sampler_filter(device, 0, 0, 1, 1);
    uint64_t uniform = sgl_buffer(device, 16, Uniform | CopyDst);
    const float tint[] = {0.5f, 0.25f, 1, 1};
    sgl_write(queue, uniform, (const uint8_t *)tint, sizeof(tint));
    uint64_t g0 = sgl_group(device, l0, (uint64_t[]){3,3,sampled, 5,2,sampler}, 6);
    uint64_t g1 = sgl_group(device, l1, (uint64_t[]){7,1,uniform}, 3);
    assert(g0 && g1);
    assert(!sgl_pipeline(device, shader, l0, 0, TEXT("vs"), TEXT("fs"), 1, 1, 0, 0, NULL, 0, NULL, 0));
    sgl_host_gpu_clear_error(host);
    uint64_t pipe = sgl_pipeline(device, shader, l0, l1, TEXT("vs"), TEXT("fs"), 1, 1, 0, 0, NULL, 0, NULL, 0);
    assert(pipe);
    uint64_t t = sgl_texture(device, 4, 4, 1, 1, 1, Target);
    uint64_t view = sgl_view(t, 0, 1);
    uint64_t result = sgl_buffer(device, 1024, Readback);
    uint64_t enc = sgl_host_encoder_new(host);
    uint64_t pass = sgl_begin(enc, view, 0, 0, 0, 1, 0, 0, 0);
    assert(pass);
    sgl_set_pipeline(pass, pipe);
    sgl_set_group(pass, 0, g0);
    sgl_set_group(pass, 1, g1);
    sgl_draw(pass, 0, 3, 1, 0);
    sgl_end(pass);
    sgl_copy_texture_to_buffer(enc, t, 0, 0, 0, 0, 4, 4, result, 0, 256, 4);
    assert(sgl_host_encoder_submit(host, enc));
    checkPixels(result, (const uint8_t[]){100, 40, 40, 255}, 1);
    sgl_release(7, g0);
    sgl_release(7, g1);
    sgl_release(6, l0);
    sgl_release(6, l1);
    sgl_release(1, uniform);
    sgl_release(2, sampler);
    sgl_release(3, sampled);
    sgl_release(4, tex);
    sgl_release(3, view);
    sgl_release(4, t);
    sgl_release(1, result);
    sgl_release(5, shader);
    sgl_release(8, pipe);
    puts("PASS Slang uniform, texture and sampler across two groups");
}

// Add a compute pipeline to a previous run's render cache. A third run
// must be able to open and use both without replacing the archive again.
static void archiveReuse(void) {
    static const char source[] =
        "//sgl:msl\n//sgl:workgroup cs 1 1 1\n"
        "#include <metal_stdlib>\nusing namespace metal;\n"
        "vertex float4 vs(uint i [[vertex_id]]) { return float4(i,0,0,1); }\n"
        "fragment float4 fs() { return float4(0.1,0.2,0.3,1); }\n"
        "kernel void cs() {}\n";
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    setenv("SGL_PIPELINE_CACHE", path.fileSystemRepresentation, 1);
    NSNumber *previous = nil;
    for (int i = 0; i < 3; i++) {
        uint64_t h = sgl_host_gpu_open_headless();
        uint64_t d = sgl_host_gpu_device(h);
        uint64_t shader = sgl_shader(d, TEXT(source));
        uint32_t target[] = {1, 0, 15}, state[10] = {1};
        uint64_t render = sgl_pipeline_3d(d, shader, NULL, 0, TEXT("vs"), TEXT("fs"), target, 3,
                                          state, 10, NULL, 0, NULL, 0);
        assert(render);
        sgl_release(8, render);
        if (i) {
            uint64_t compute = sgl_compute_pipeline(d, shader, 0, 0, TEXT("cs"), TEXT(""));
            assert(compute);
            sgl_release(9, compute);
        }
        sgl_release(5, shader);
        sgl_host_gpu_close(h);
        NSNumber *file = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileSystemFileNumber];
        assert(file);
        if (i == 1) assert(![previous isEqual:file]);
        if (i == 2) assert([previous isEqual:file]);
        previous = file;
    }
    assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
    puts("PASS render and compute pipelines survive a cache update without another rewrite");
}

int main(void) {
    @autoreleasepool {
        host = sgl_host_gpu_open_headless();
        device = sgl_host_gpu_device(host);
        queue = sgl_host_gpu_queue(host);
        assert(host && device && queue);
        id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
        assert(sgl_limit(device, 1) == gpu.maxBufferLength && sgl_limit(device, 0) >= 16384);
        assert(sgl_host_gpu_has_timestamps(host) && sgl_host_gpu_timestamp_period(host) > 0);
        printf("PASS headless host on %s\n", gpu.name.UTF8String);
        uploadBurst();
        pipelineSwitches();
        trackedSubmission();
        ordering();
        transfers();
        test_diagnostic_readback(host, device, queue);
        render();
        offlineWorkgroup();
        offlineSizes();
        traceStorage();
        stencilClear();
        waitOldestTiming();
        computeAndTiming();
        slang();
        assert(!sgl_host_gpu_error(host));
    }
    headlessFrames();
    sgl_host_gpu_close(host);
    @autoreleasepool { archiveReuse(); }
    return 0;
}
