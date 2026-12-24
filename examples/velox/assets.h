// SPDX-License-Identifier: MIT OR Apache-2.0
// Native host for the little-endian files produced by prepare-thalassa.py.
// Map the files only for scene construction. Blood owns placement and shading.
#import <Foundation/Foundation.h>
#include "host.h"

static NSData *asset(NSURL *root, NSString *name, size_t stride) {
    NSURL *url = [root URLByAppendingPathComponent:name];
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:&error];
    if (!data.length || data.length % stride) {
        fprintf(stderr, "%s: %s\n", url.fileSystemRepresentation,
                error ? error.localizedDescription.UTF8String : "invalid resource size");
        exit(1);
    }
    return data;
}

static WGPUTexture sampled(WGPUDevice device, WGPUTextureFormat format, uint32_t side, uint32_t levels) {
    WGPUTextureDescriptor d = WGPU_TEXTURE_DESCRIPTOR_INIT;
    d.format = format;
    d.size = (WGPUExtent3D){side, side, 1};
    d.mipLevelCount = levels;
    d.usage = WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst;
    return wgpuDeviceCreateTexture(device, &d);
}

static void upload_level(WGPUQueue queue, WGPUTexture texture, uint32_t level, uint32_t side,
                         uint32_t channels, const void *pixels) {
    WGPUTexelCopyTextureInfo dest = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    dest.texture = texture;
    dest.mipLevel = level;
    WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    layout.bytesPerRow = side * channels;
    wgpuQueueWriteTexture(queue, &dest, pixels, side * layout.bytesPerRow, &layout,
                          &(WGPUExtent3D){side, side, 1});
}

static void invalid_texture(void) {
    fputs("Malformed Thalassa texture data\n", stderr);
    exit(1);
}

static uint64_t load_tour(WGPUDevice device, WGPUQueue queue, NSURL *root, uint32_t w, uint32_t h) {
    NSData *textures = asset(root, @"textures.bin", 4);
    NSData *vertices = asset(root, @"vertices.bin", sizeof(sgl_velox_Vertex));
    NSData *indices = asset(root, @"indices.bin", sizeof(uint32_t));
    NSData *meshes = asset(root, @"meshes.bin", sizeof(demo_Primitive));
    const uint32_t *data = textures.bytes;
    size_t pos = 0, words = textures.length / 4;
    NSMutableData *views = [NSMutableData data];
    while (pos < words) {
        if (words - pos < 2) invalid_texture();
        uint32_t side = data[pos++], srgb = data[pos++];
        if (!side || side > 8192 || (side & (side - 1))) invalid_texture();
        uint32_t levels = 32 - __builtin_clz(side);
        WGPUTextureFormat format = srgb ? WGPUTextureFormat_RGBA8UnormSrgb : WGPUTextureFormat_RGBA8Unorm;
        WGPUTexture texture = sampled(device, format, side, levels);
        for (uint32_t level = 0; level < levels; ++level, side >>= 1) {
            if (words - pos < side * side) invalid_texture();
            upload_level(queue, texture, level, side, 4, data + pos);
            pos += side * side;
        }
        uint64_t view = HANDLE(wgpuTextureCreateView(texture, NULL));
        [views appendBytes:&view length:sizeof(view)];
        wgpuTextureRelease(texture);
    }

    enum { SIDE = 1024 };
    WGPUTexture coast = sampled(device, WGPUTextureFormat_R8Unorm, SIDE, 1);
    WGPUTextureView shoreline = wgpuTextureCreateView(coast, NULL);
    NSMutableData *pixels = [NSMutableData dataWithLength:SIDE * SIDE];
    uint32_t counts[3];
    uint64_t renderer = demo_tour_create(HANDLE(device), HANDLE(queue), HANDLE(shoreline), w, h,
        vertices.bytes, vertices.length / sizeof(sgl_velox_Vertex), indices.bytes, indices.length / 4,
        meshes.bytes, meshes.length / sizeof(demo_Primitive), views.bytes, views.length / sizeof(uint64_t),
        pixels.mutableBytes, pixels.length, counts, 3);
    check_blood("demo_tour_create", renderer);
    upload_level(queue, coast, 0, SIDE, 1, pixels.bytes);
    wgpuTextureViewRelease(shoreline);
    wgpuTextureRelease(coast);
    const uint64_t *handles = views.bytes;
    for (size_t i = 0; i < views.length / sizeof(uint64_t); ++i) {
        wgpuTextureViewRelease((WGPUTextureView)(uintptr_t)handles[i]);
    }
    fprintf(stderr, "%u instances, %u point lights, %u GI emitters\n", counts[0], counts[1], counts[2]);
    return renderer;
}
