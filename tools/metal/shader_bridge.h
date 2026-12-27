// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t group;
    uint32_t binding;
    uint8_t resource_kind;  // buffer 1, texture 2, sampler 3, acceleration structure 4,
                            // texture argument buffer 5, sampler argument buffer 6
    uint32_t metal_index;   // buffer slot for kinds 1, 4, 5 and 6
} SglMslBinding;

typedef struct {
    char *msl_source;       // UTF-8, NUL terminated
    size_t msl_len;         // excludes NUL
    char *entry_name;       // pass directly to newFunctionWithName:
    char *error;            // diagnostic on failure, NULL on success
    uint32_t workgroup_size[3]; // zero for graphics
    uint8_t engine_layout;  // SGL engine source with virtual lengths in group 7
    // Active Slang resources. The unified descriptor layout supplies SGL
    // group/binding, the Metal layout supplies the per-kind argument index.
    SglMslBinding *bindings;
    size_t bindings_len;
} SglMslResult;

// Pass a fresh writable result and release it with sgl_msl_free on either path.
// Stage is one bit (vertex 1, fragment 2, compute 4).
// Slang entry and optional overrides are NUL terminated. Overrides become
// preprocessor definitions. Source begins with //sgl:slang.
void sgl_msl_free(SglMslResult *result);
uint32_t sgl_slang_available(void);
uint32_t sgl_slang_to_msl(const uint8_t *slang_src, size_t len, uint32_t stage,
                          const char *entry, const char *overrides, SglMslResult *out);

#ifdef __cplusplus
}
#endif
