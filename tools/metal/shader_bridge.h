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
    uint8_t stage_mask;     // vertex 1, fragment 2, compute 4
    uint8_t resource_kind;  // buffer 1, texture 2, sampler 3, acceleration structure 4,
                            // texture argument buffer 5, sampler argument buffer 6
    uint8_t is_mutable;     // writable storage buffer or texture
    uint8_t _pad;
    uint32_t metal_index;   // buffer slot for kinds 1, 4, 5 and 6
    uint32_t array_count;   // layout length for kinds 5 and 6, otherwise zero
} SglMslBinding;

typedef struct {
    char *msl_source;       // UTF-8, NUL terminated
    size_t msl_len;         // excludes NUL
    char *entry_name;       // pass directly to newFunctionWithName:
    char *error;            // diagnostic on failure, NULL on success
    uint32_t workgroup_size[3]; // zero for graphics
    int32_t sizes_buffer_slot;  // -1 when unused
    uint32_t needs_sizes_mask;  // bit k set if sizes[k] is read, zero-fill other words
    uint32_t sizes_count;
    // sizes[k] = bound byte length of (sizes_groups[k], sizes_bindings[k]).
    // Preserve Naga's order, including unused fields. No Metal slot sorting.
    uint32_t *sizes_groups;
    uint32_t *sizes_bindings;
    // Active Slang resources. The unified descriptor layout supplies SGL
    // group/binding, the Metal layout supplies the per-kind argument index.
    SglMslBinding *bindings;
    size_t bindings_len;
} SglMslResult;

// Both translators return 1 on success, 0 on failure. Pass a fresh writable
// result and release it with sgl_msl_free on either path. Inputs are borrowed.
// Stage is one bit. Overrides are newline-separated NAME=number pairs.
// Counted inputs may be NULL only for length zero. Use -1 for no sizes slot.
// Vertex attributes use Metal stage-in. Set allow_point_size for point draws.
uint32_t sgl_wgsl_to_msl(const uint8_t *wgsl_source, size_t wgsl_len, uint32_t stage,
                         const uint8_t *entry_point, size_t entry_len,
                         const uint8_t *overrides, size_t overrides_len,
                         const SglMslBinding *bindings, size_t bindings_len,
                         int32_t sizes_buffer_slot, uint32_t allow_point_size,
                         SglMslResult *out);
void sgl_msl_free(SglMslResult *result);

// Slang entry and optional overrides are NUL terminated. Overrides become
// preprocessor definitions. Slang source may include the //sgl:slang marker.
uint32_t sgl_slang_available(void);
uint32_t sgl_slang_to_msl(const uint8_t *slang_src, size_t len, uint32_t stage,
                          const char *entry, const char *overrides, SglMslResult *out);

#ifdef __cplusplus
}
#endif
