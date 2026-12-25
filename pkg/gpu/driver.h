#pragma once
#include <stdint.h>
#include <stddef.h>

// Handles are borrowed wgpu-native object pointers on 64-bit hosts and table
// indices on WebGPU. Zero means absent. Release created handles once.
typedef uint64_t SglHandle;
// Format codes: 1 RGBA8, 2 RGBA8 sRGB, 3 BGRA8, 4 BGRA8 sRGB, 5 RGBA16Float, 6 Depth32Float.
// limit 0 maxTextureDimension2D, 1 maxBufferSize, 2 maxStorageBufferBindingSize
uint64_t sgl_limit(SglHandle device, uint32_t which);
SglHandle sgl_buffer(SglHandle device, uint64_t size, uint32_t usage); // WebGPU usage flags
void sgl_write(SglHandle queue, SglHandle buffer, const uint8_t *bytes, size_t length);
void sgl_rows(SglHandle queue, SglHandle buffer, const float (*data)[4], size_t rows);
SglHandle sgl_texture(SglHandle device, uint32_t w, uint32_t h, uint32_t layers, uint32_t format, uint32_t samples, uint32_t usage);
SglHandle sgl_view(SglHandle texture, uint32_t base, uint32_t layers); // 1 = D2, >1 = D2Array, 0 = single-layer D2Array
SglHandle sgl_sampler(SglHandle device, uint32_t compare, uint32_t repeat, uint32_t anisotropy); // linear; repeat enables mip linear
SglHandle sgl_shader(SglHandle device, const uint8_t *source, size_t len);
// Layout words per binding: index, visibility (1 vertex 2 fragment 3 both), type
// (1 uniform 2 read-only storage 3 filter sampler 4 comparison sampler 5 float2d 6 float2darray 7 depth2darray)
SglHandle sgl_layout(SglHandle device, const uint32_t *words, size_t count);
// Bind words (u64) per entry: index, kind (1 buffer 2 sampler 3 view), handle
SglHandle sgl_group(SglHandle device, SglHandle layout, const uint64_t *words, size_t count);
// Depth 0 none 1 read-only 2 write 3 write+bias(1,1.2); compare LessEqual.
// Blend 0 none 1 src alpha preserve dst alpha 2 additive. Optional override name (value true).
// Vertex words per attribute: slot, stride, step(0 vertex 1 instance), location, offset,
// format (1 float32x2 2 float32x3 3 float32x4 4 unorm16x4). Sorted by slot.
SglHandle sgl_pipeline(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
    uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
    const uint8_t *override_name, size_t name_len, const uint32_t *attribs, size_t count);
// start/end UINT32_MAX means absent. load/store apply to both color and depth.
SglHandle sgl_begin(SglHandle encoder, SglHandle color, SglHandle depth, SglHandle resolve,
    uint32_t load, uint32_t store, SglHandle query, uint32_t start, uint32_t end);
void sgl_write_texture(SglHandle queue, SglHandle texture, uint32_t x, uint32_t y, uint32_t layer,
    uint32_t w, uint32_t h, uint32_t bytes_per_row, const uint8_t *data, size_t length);
SglHandle sgl_sampler_filter(SglHandle device, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t anisotropy);
// 1..4 triples: format, blend (also 3 premultiplied), RGBA bitmask (0 = all).
// Fragment overrides are newline-separated NAME=number pairs (0/1 for booleans).
SglHandle sgl_pipeline_ex(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
    const uint32_t *targets, size_t target_words, uint32_t samples, uint32_t depth,
    const uint8_t *overrides, size_t length, const uint32_t *attribs, size_t count);
// Per view: two load/store flags and four clear components. Counts in elements.
SglHandle sgl_begin_mrt(SglHandle encoder, const SglHandle *views, size_t count,
    const uint32_t *ops, size_t op_count, const float *clears, size_t clear_count,
    SglHandle depth, uint32_t depth_load, uint32_t depth_store);
void sgl_set_viewport(SglHandle pass, float x, float y, float w, float h, float min_depth, float max_depth);
void sgl_set_scissor(SglHandle pass, uint32_t x, uint32_t y, uint32_t w, uint32_t h);
void sgl_draw_vertices(SglHandle pass, uint32_t first, uint32_t count);
void sgl_set_pipeline(SglHandle pass, SglHandle pipeline);
void sgl_set_group(SglHandle pass, uint32_t slot, SglHandle group);
void sgl_vertex(SglHandle pass, uint32_t slot, SglHandle buffer);
void sgl_index(SglHandle pass, SglHandle buffer);
void sgl_draw(SglHandle pass, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first_instance);
void sgl_end(SglHandle pass); // consumes pass
// Kind 1 buffer 2 sampler 3 view 4 texture 5 shader 6 layout 7 group 8 pipeline
void sgl_release(uint32_t kind, SglHandle handle);
void sgl_retain_view(SglHandle view);
