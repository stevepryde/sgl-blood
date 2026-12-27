// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char *hlsl_source;
    size_t hlsl_len;
    char *entry_name;
    char *error;
    uint32_t workgroup_size[3];
} SglHlslResult;

uint32_t sgl_wgsl_to_hlsl(const uint8_t *wgsl_source, size_t wgsl_len, uint32_t stage,
                          const uint8_t *entry_point, size_t entry_len,
                          const uint8_t *overrides, size_t overrides_len,
                          SglHlslResult *out);
// Layout entries are triples of group, binding number and element count.
uint32_t sgl_wgsl_to_hlsl_with_layout(const uint8_t *wgsl_source, size_t wgsl_len, uint32_t stage,
                                      const uint8_t *entry_point, size_t entry_len,
                                      const uint8_t *overrides, size_t overrides_len,
                                      const uint32_t (*bindings)[3], size_t binding_count, SglHlslResult *out);
void sgl_hlsl_free(SglHlslResult *result);

uint32_t sgl_slang_d3d12_available(void);
uint32_t sgl_slang_to_hlsl(const uint8_t *slang_src, size_t len, uint32_t stage,
                           const char *entry, const char *overrides, SglHlslResult *out);

typedef struct {
    uint8_t *dxil_bytes;
    size_t dxil_len;
    char *error;
} SglDxilResult;

uint32_t sgl_hlsl_to_dxil(const char *hlsl_source, size_t hlsl_len, uint32_t stage,
                          const char *entry, const char *overrides, SglDxilResult *out);
void sgl_dxil_free(SglDxilResult *result);

#ifdef __cplusplus
}

// The standalone C entry point accepts native HLSL. Pipelines also compile
// Naga output, which needs HLSL 2018's component-wise conditional operator.
uint32_t sgl_hlsl_to_dxil(const char *hlsl_source, size_t hlsl_len, uint32_t stage,
                          const char *entry, const char *overrides, SglDxilResult *out, bool from_naga);
#endif
