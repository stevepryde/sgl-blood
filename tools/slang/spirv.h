// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t *spv_words;
    size_t spv_len; // Word count, not byte count.
    char *entry_name;
    char *error;
    uint32_t workgroup_size[3];
} SglSpvResult;

uint32_t sgl_slang_spirv_available(void);
// Stage 1 vertex, 2 fragment, 4 compute. Overrides are NAME=number lines or NULL.
// Release the result with sgl_spv_free on success and failure.
uint32_t sgl_slang_to_spv(const uint8_t *slang_src, size_t len, uint32_t stage,
                          const char *entry, const char *overrides, SglSpvResult *out);
void sgl_spv_free(SglSpvResult *result);

#ifdef __cplusplus
}
#endif
