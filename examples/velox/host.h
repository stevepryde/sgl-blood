// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared startup and texture helpers for the native example hosts.
#pragma once
#include "pkg/gpu/driver.h"
#include "pkg/host/gpu_host.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "demo.h"

enum {
    SGL_FMT_RGBA8 = 1,
    SGL_FMT_RGBA8_SRGB = 2,
    SGL_FMT_BGRA8 = 3,
    SGL_FMT_R8 = 7,

    SGL_BUF_MAP_READ = 0x0001,
    SGL_BUF_COPY_DST = 0x0008,

    SGL_TEX_COPY_SRC = 0x0001,
    SGL_TEX_COPY_DST = 0x0002,
    SGL_TEX_SAMPLED = 0x0004,
    SGL_TEX_RENDER_ATTACHMENT = 0x0010,

    SGL_KIND_BUFFER = 1,
    SGL_KIND_VIEW = 3,
    SGL_KIND_TEXTURE = 4,
};

static void check_blood(const char *operation, uint64_t result) {
    int code = blood_last_trap_code();
    if (code) {
        fprintf(stderr, "%s trapped (%d): %s\n", operation, code, blood_last_trap_msg());
        exit(1);
    }
    if (!result) {
        fprintf(stderr, "%s failed\n", operation);
        exit(1);
    }
}

static inline uint64_t solid(uint64_t device, uint64_t queue,
                             uint32_t format, const uint8_t rgba[4]) {
    uint64_t texture = sgl_texture(device, 1, 1, 1, format, 1,
                                   SGL_TEX_SAMPLED | SGL_TEX_COPY_DST);
    if (!texture) {
        fputs("solid texture allocation failed\n", stderr);
        exit(1);
    }
    sgl_write_texture(queue, texture, 0, 0, 0, 1, 1, 4, rgba, 4);
    uint64_t view = sgl_view(texture, 0, 1);
    sgl_release(SGL_KIND_TEXTURE, texture);
    if (!view) {
        fputs("solid view allocation failed\n", stderr);
        exit(1);
    }
    return view;
}
