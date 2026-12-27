// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <stdbool.h>
#include <stddef.h>

// The generated registry and its embedded metallib bytes live for the process.
typedef struct {
    const unsigned char *bytes;
    size_t length;
    const char *metadata;
} SglMetalLibrary;

#ifdef __cplusplus
extern "C"
#endif
bool sgl_metal_library(const char *key, SglMetalLibrary *out);
