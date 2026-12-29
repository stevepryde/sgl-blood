// SPDX-License-Identifier: MIT OR Apache-2.0
// Native host for the little-endian files produced by the Blood Thalassa asset converter.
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

static uint64_t sampled(uint64_t device, uint32_t format, uint32_t side, uint32_t levels) {
    uint64_t texture = sgl_texture_ex(device, side, side, 1, levels, format, 1,
                                      SGL_TEX_SAMPLED | SGL_TEX_COPY_DST);
    if (!texture) {
        fputs("Thalassa texture allocation failed\n", stderr);
        exit(1);
    }
    return texture;
}

static void upload_level(uint64_t queue, uint64_t texture, uint32_t level, uint32_t side,
                         uint32_t channels, const void *pixels) {
    uint32_t pitch = side * channels;
    sgl_write_texture_3d(queue, texture, 0, 0, 0, level, side, side, 1,
                         pitch, side, (const uint8_t *)pixels, (size_t)side * pitch);
}

static void invalid_texture(void) {
    fputs("Malformed Thalassa texture data\n", stderr);
    exit(1);
}

static uint64_t load_tour(uint64_t device, uint64_t queue, NSURL *root, uint32_t w, uint32_t h) {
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
        uint32_t format = srgb ? SGL_FMT_RGBA8_SRGB : SGL_FMT_RGBA8;
        uint64_t texture = sampled(device, format, side, levels);
        for (uint32_t level = 0; level < levels; ++level, side >>= 1) {
            if (words - pos < side * side) invalid_texture();
            upload_level(queue, texture, level, side, 4, data + pos);
            pos += side * side;
        }
        uint64_t view = sgl_view(texture, 0, 1);
        if (!view) {
            fputs("Thalassa texture view allocation failed\n", stderr);
            exit(1);
        }
        [views appendBytes:&view length:sizeof(view)];
        sgl_release(SGL_KIND_TEXTURE, texture);
    }

    enum { SIDE = 1024 };
    uint64_t coast = sampled(device, SGL_FMT_R8, SIDE, 1);
    uint64_t shoreline = sgl_view(coast, 0, 1);
    if (!shoreline) {
        fputs("Thalassa shoreline view allocation failed\n", stderr);
        exit(1);
    }
    NSMutableData *pixels = [NSMutableData dataWithLength:SIDE * SIDE];
    uint32_t counts[3];
    uint64_t renderer = demo_tour_create(device, queue, shoreline, w, h,
        vertices.bytes, vertices.length / sizeof(sgl_velox_Vertex), indices.bytes, indices.length / 4,
        meshes.bytes, meshes.length / sizeof(demo_Primitive), views.bytes, views.length / sizeof(uint64_t),
        pixels.mutableBytes, pixels.length, counts, 3);
    check_blood("demo_tour_create", renderer);
    upload_level(queue, coast, 0, SIDE, 1, pixels.bytes);
    sgl_release(SGL_KIND_VIEW, shoreline);
    sgl_release(SGL_KIND_TEXTURE, coast);
    const uint64_t *handles = views.bytes;
    for (size_t i = 0; i < views.length / sizeof(uint64_t); ++i) {
        sgl_release(SGL_KIND_VIEW, handles[i]);
    }
    fprintf(stderr, "%u instances, %u point lights, %u GI emitters\n", counts[0], counts[1], counts[2]);
    return renderer;
}
