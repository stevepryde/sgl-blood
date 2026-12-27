// SPDX-License-Identifier: MIT OR Apache-2.0
#include "../../pkg/gpu/driver.h"
#include <string.h>

typedef struct {
    uint32_t offset, length;
} Range;

typedef struct {
    const char *key;
    uint32_t first, count;
    uint32_t library, length, metadata;
} Asset;

#include "shader_index.h"
#ifdef _MSC_VER
static const unsigned char sgl_shader_data[] = {
#include "shader_bytes.inc"
};
#else
extern const unsigned char sgl_shader_data[];
#endif

static const Asset *lookup(const uint8_t *key, size_t length) {
    if (!key || !length) return NULL;
    size_t lo = 0, hi = sizeof(assets) / sizeof(*assets);
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        const Asset *asset = &assets[mid];
        size_t n = strlen(asset->key);
        int cmp = memcmp(key, asset->key, n < length ? n : length);
        if (!cmp && n == length) return asset;
        if (cmp < 0 || (!cmp && length < n)) hi = mid;
        else lo = mid + 1;
    }
    return NULL;
}

uint64_t sgl_shader_asset(const uint8_t *key, size_t length, uint8_t *out, size_t capacity) {
    const Asset *asset = lookup(key, length);
    if (!asset) return 0;
    const Range *parts = ranges + asset->first;
    size_t total = 0;
    for (uint32_t i = 0; i < asset->count; i++) total += parts[i].length;
    if (out && capacity >= total) {
        for (uint32_t i = 0; i < asset->count; i++) {
            memcpy(out, sgl_shader_data + parts[i].offset, parts[i].length);
            out += parts[i].length;
        }
    }
    return total;
}

#ifdef __APPLE__
#include "../metal/metal_library.h"

bool sgl_metal_library(const char *key, SglMetalLibrary *out) {
    const Asset *asset = lookup((const uint8_t *)key, strlen(key));
    if (!asset || !asset->length) return false;
    out->bytes = sgl_shader_data + asset->library;
    out->length = asset->length;
    out->metadata = (const char *)sgl_shader_data + asset->metadata;
    return true;
}
#endif
