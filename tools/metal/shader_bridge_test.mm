// SPDX-License-Identifier: MIT OR Apache-2.0
// tools/metal/build.sh && MTL_DEBUG_LAYER=1 out/sgl-metal/shader_bridge_test
// SGL_SLANG_LIB=/nonexistent/libslang.dylib out/sgl-metal/shader_bridge_test --absent
#import <Metal/Metal.h>
#include "shader_bridge.h"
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
        }

        const char *wgsl = R"(
            enable wgpu_binding_array;
            @group(2) @binding(0) var maps: binding_array<texture_2d<f32>>;
            @group(2) @binding(1) var filters: binding_array<sampler>;
            @group(0) @binding(0) var<storage,read_write> pixels: array<vec4f>;
            @compute @workgroup_size(1) fn shade(@builtin(global_invocation_id) id: vec3u) {
                pixels[id.x] = textureSampleLevel(maps[id.x],filters[id.y],vec2f(0.5),0.0);
            }
        )";
        SglMslBinding bindings[] = {{2,0,4,5,0,0,8,64}, {2,1,4,6,0,0,9,18}, {0,0,4,1,1,0,1,0}};
        sgl_wgsl_to_msl((const uint8_t *)wgsl, strlen(wgsl), 4, (const uint8_t *)"shade", 5,
                        nullptr, 0, bindings, 3, 22, 0, &result);
        auto shade = compile(device, result);
        NSError *error = nil;
        if (![device newComputePipelineStateWithFunction:shade error:&error]) {
            NSLog(@"%@", error);
            return 1;
        }
        puts("Metal shader bridge passed");
    }
}
