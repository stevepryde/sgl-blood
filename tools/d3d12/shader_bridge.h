// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "../slang/spirv.h"

#ifdef __cplusplus
#include <string>
#include <vector>

// SGL bind groups occupy spaces 0..3. SPIRV-Cross uses b0 in a private
// space for the draw offsets or compute grid absent from Shader Model 6.6.
constexpr uint32_t SGL_D3D_BUILTIN_SPACE = 4;

struct SglD3dRayLayout {
    uint32_t maps, samplers;
};

// For a graphics pair, lower the fragment stage first and share its input
// locations with the vertex stage. Standalone stages need no linkage.
bool sgl_spv_to_hlsl(const SglSpvResult &spv, const SglD3dRayLayout *layouts, size_t layout_count,
                     std::string &source, bool &uses_builtins, std::vector<uint32_t> *fragment_inputs = nullptr);

extern "C" {
#endif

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
#endif
