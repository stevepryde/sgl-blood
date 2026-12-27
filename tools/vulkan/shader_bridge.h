// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t *spv_words;
    size_t spv_len;
    char *entry_name;
    char *error;
    uint32_t workgroup_size[3];
} SglSpvResult;

uint32_t sgl_wgsl_to_spv(const uint8_t *wgsl_source, size_t wgsl_len, uint32_t stage,
                         const uint8_t *entry_point, size_t entry_len,
                         const uint8_t *overrides, size_t overrides_len,
                         SglSpvResult *out);
// Layout entries are triples of descriptor set, binding number and element count.
uint32_t sgl_wgsl_to_spv_with_layout(const uint8_t *wgsl_source, size_t wgsl_len, uint32_t stage,
                                     const uint8_t *entry_point, size_t entry_len,
                                     const uint8_t *overrides, size_t overrides_len,
                                     const uint32_t (*bindings)[3], size_t binding_count, SglSpvResult *out);
void sgl_spv_free(SglSpvResult *result);

uint32_t sgl_slang_vk_available(void);
uint32_t sgl_slang_to_spv(const uint8_t *slang_src, size_t len, uint32_t stage,
                          const char *entry, const char *overrides, SglSpvResult *out);

#ifdef __cplusplus
}
#endif
