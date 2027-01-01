// SPDX-License-Identifier: MIT OR Apache-2.0
// tools/metal/build.sh && MTL_DEBUG_LAYER=1 out/sgl-metal/shader_bridge_test
// SGL_SLANG_LIB=/nonexistent/libslang.dylib out/sgl-metal/shader_bridge_test --absent
#import <Metal/Metal.h>
// Exercise the internal lowering pass and simulate an SDK change in this process.
#include "slang_bridge.cpp"
#include <cassert>
#include <cstdio>
#include <cstring>

static id<MTLFunction> compile(id<MTLDevice> device, SglMslResult &result) {
    if (result.error) {
        fprintf(stderr, "%s\n", result.error);
        abort();
    }
    auto options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion3_1;
    NSError *error = nil;
    NSString *source = [[NSString alloc] initWithBytes:result.msl_source length:result.msl_len
                                             encoding:NSUTF8StringEncoding];
    auto library = [device newLibraryWithSource:source options:options error:&error];
    auto function = [library newFunctionWithName:@(result.entry_name)];
    if (!function) {
        NSLog(@"%@: %@\n%@", @(result.entry_name), error, source);
        abort();
    }
    sgl_msl_free(&result);
    return function;
}

// Use an observable substitute for Metal's opaque intersection parameters.
// A closest hit is also a legal first hit, so a scene cannot distinguish the modes.
static void rayQueries(id<MTLDevice> device) {
    std::string msl = R"(
        #include <metal_stdlib>
        namespace raytracing {
            struct intersection_params {
                bool any = false;
                void accept_any_intersection(bool enabled) { any = enabled; }
            };
        }
        bool first(uint flags) {
            raytracing::intersection_params params;
            return params.any;
        }
        bool second(uint flags) {
            raytracing::intersection_params params;
            return params.any;
        }
        [[kernel]] void probe(device uint *results [[buffer(0)]]) {
            results[0] = first(4);
            results[1] = second(4);
            results[2] = second(1);
        }
    )";
    std::vector<SglMslBinding> bindings;
    assert(engineLayout(msl, SLANG_STAGE_COMPUTE, false, bindings));
    SglMslResult result{};
    result.msl_source = strdup(msl.c_str());
    result.msl_len = msl.size();
    result.entry_name = strdup("probe");
    auto pipeline = [device newComputePipelineStateWithFunction:compile(device, result) error:nil];
    assert(pipeline);
    auto buffer = [device newBufferWithLength:12 options:MTLResourceStorageModeShared];
    auto command = [[device newCommandQueue] commandBuffer];
    auto enc = [command computeCommandEncoder];
    [enc setComputePipelineState:pipeline];
    [enc setBuffer:buffer offset:0 atIndex:0];
    [enc dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
    [enc endEncoding];
    [command commit];
    [command waitUntilCompleted];
    assert(command.status == MTLCommandBufferStatusCompleted);
    auto modes = static_cast<uint32_t *>(buffer.contents);
    assert(modes[0] && modes[1] && !modes[2]);
}

static void columnMajor(id<MTLDevice> device) {
    const char src[] = R"(//sgl:slang metal column-major
        struct Input { float3 p; float weight; float4x4 transform; };
        [[vk::binding(18,1)]] ConstantBuffer<Input> data;
        [[vk::binding(24,2)]] RWStructuredBuffer<float4> dst;
        [shader("compute")][numthreads(1,1,1)] void transformPoint() {
            dst[0] = mul(data.transform, float4(data.p, data.weight));
        }
    )";
    SglMslResult result{};
    assert(sgl_slang_to_msl((const uint8_t *)src, sizeof(src)-1, 4, "transformPoint", "", &result));
    assert(result.engine_layout && result.bindings_len == 2);
    unsigned input = 2, output = 2;
    for (size_t i = 0; i < result.bindings_len; ++i) {
        auto b = result.bindings[i];
        if (b.group == 1 && b.binding == 18) input = b.metal_index;
        if (b.group == 2 && b.binding == 24) output = b.metal_index;
    }
    assert(input < 2 && output < 2 && input != output);
    auto pipeline = [device newComputePipelineStateWithFunction:compile(device, result) error:nil];
    assert(pipeline);
    float data[] = {1,2,3,2, 1,0,0,0, 0,1,0,0, 0,0,1,0, 4,5,6,1};
    auto buffer = [device newBufferWithLength:16 options:MTLResourceStorageModeShared];
    auto command = [[device newCommandQueue] commandBuffer];
    auto enc = [command computeCommandEncoder];
    [enc setComputePipelineState:pipeline];
    [enc setBytes:data length:sizeof(data) atIndex:input];
    [enc setBuffer:buffer offset:0 atIndex:output];
    [enc dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
    [enc endEncoding];
    [command commit];
    [command waitUntilCompleted];
    assert(command.status == MTLCommandBufferStatusCompleted);
    auto p = static_cast<float *>(buffer.contents);
    assert(p[0] == 9 && p[1] == 12 && p[2] == 15 && p[3] == 2);
}

static void diskCache() {
    auto files = NSFileManager.defaultManager;
    NSString *root = [@"out" stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *dir = [root stringByAppendingPathComponent:@"msl"];
    setenv("SGL_PIPELINE_CACHE", [root stringByAppendingPathComponent:@"test.metallib"].fileSystemRepresentation, 1);
    auto translate = [&] {
        const char src[] = "//sgl:slang\n[shader(\"compute\")][numthreads(1,1,1)] void cached() {}";
        SglMslResult result{};
        assert(sgl_slang_to_msl((const uint8_t *)src, sizeof(src)-1, 4, "cached", "", &result));
        sgl_msl_free(&result);
        return [files contentsOfDirectoryAtPath:dir error:nil].count;
    };
    assert(translate() == 1);
    assert(translate() == 1);
    compiler().buildTag += "-different-sdk";
    assert(translate() == 2);
    assert([files removeItemAtPath:root error:nil]);
}

int main(int argc, char **) {
    @autoreleasepool {
        auto device = MTLCreateSystemDefaultDevice();
        assert(device);
        SglMslResult result;
        const char *slang = R"(//sgl:slang
            [shader("vertex")] float4 vs(uint i : SV_VertexID) : SV_Position {
                return float4(float(i & 1), float(i >> 1), 0, 1);
            }
            [shader("fragment")] float4 fs() : SV_Target { return float4(RED,0,0,1); }
            [shader("compute")] [numthreads(WIDTH,2,1)] void main() {}
        )";
        auto translate = [&](uint32_t stage, const char *name) {
            return sgl_slang_to_msl((const uint8_t *)slang, strlen(slang), stage, name,
                                    "RED=0.5\nWIDTH=8\n", &result);
        };
        if (argc > 1) {
            assert(!sgl_slang_available());
            assert(!translate(1, "vs") && result.error);
            sgl_msl_free(&result);
        } else {
            assert(sgl_slang_available());
            auto pipeline = [MTLRenderPipelineDescriptor new];
            translate(1, "vs");
            pipeline.vertexFunction = compile(device, result);
            translate(2, "fs");
            pipeline.fragmentFunction = compile(device, result);
            pipeline.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            NSError *error = nil;
            if (![device newRenderPipelineStateWithDescriptor:pipeline error:&error]) {
                NSLog(@"%@", error);
                return 1;
            }
            translate(4, "main");
            assert(result.workgroup_size[0] == 8 && result.workgroup_size[1] == 2 && result.workgroup_size[2] == 1);
            auto compute = compile(device, result);
            assert([device newComputePipelineStateWithFunction:compute error:&error]);
            assert(!translate(2, "vs") && result.error);
            sgl_msl_free(&result);
            assert(!translate(1, "absent") && result.error);
            sgl_msl_free(&result);
            assert(!sgl_slang_to_msl((const uint8_t *)slang, strlen(slang), 4, "main",
                                     "RED=0.5\nWIDTH=8\nWIDTH=8\n", &result) && result.error);
            sgl_msl_free(&result);
            slang = R"(//sgl:slang metal
                [[vk::binding(0,2)]] Texture2D<float4> ray_maps[];
                [[vk::binding(1,2)]] SamplerState ray_samplers[];
                [[vk::binding(0,0)]] RWStructuredBuffer<float4> pixels;
                [shader("compute")][numthreads(1,1,1)] void shade(uint3 id : SV_DispatchThreadID) {
                    pixels[id.x] = ray_maps[id.x].SampleLevel(ray_samplers[id.y],float2(0.5),0);
                }
            )";
            translate(4, "shade");
            auto shade = compile(device, result);
            assert([device newComputePipelineStateWithFunction:shade error:&error]);
            slang = "//sgl:slang\n[shader(\"compute\")][numthreads(1,1,1)] void main() { unknown(); }";
            assert(!translate(4, "main") && result.error);
            sgl_msl_free(&result);
        }
        if (argc == 1) { columnMajor(device); rayQueries(device); diskCache(); }
        puts("Metal shader bridge passed");
    }
}
