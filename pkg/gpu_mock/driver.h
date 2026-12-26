// SPDX-License-Identifier: MIT OR Apache-2.0
// Self-contained copy of pkg/gpu/driver.h so sgl.gpu_mock compiles cleanly
// inside Blood's isolated external package cache without ../ includes.
#pragma once
#include <stdint.h>
#include <stddef.h>

typedef uint64_t SglHandle;
uint64_t sgl_limit(SglHandle device, uint32_t which);
SglHandle sgl_buffer(SglHandle device, uint64_t size, uint32_t usage);
void sgl_write(SglHandle queue, SglHandle buffer, const uint8_t *bytes, size_t length);
void sgl_rows(SglHandle queue, SglHandle buffer, const float (*data)[4], size_t rows);
SglHandle sgl_texture(SglHandle device, uint32_t w, uint32_t h, uint32_t layers, uint32_t format, uint32_t samples, uint32_t usage);
SglHandle sgl_view(SglHandle texture, uint32_t base, uint32_t layers);
SglHandle sgl_sampler(SglHandle device, uint32_t compare, uint32_t repeat, uint32_t anisotropy);
SglHandle sgl_shader(SglHandle device, const uint8_t *source, size_t len);
SglHandle sgl_layout(SglHandle device, const uint32_t *words, size_t count);
SglHandle sgl_group(SglHandle device, SglHandle layout, const uint64_t *words, size_t count);
SglHandle sgl_pipeline(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
    uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
    const uint8_t *override_name, size_t name_len, const uint32_t *attribs, size_t count);
SglHandle sgl_begin(SglHandle encoder, SglHandle color, SglHandle depth, SglHandle resolve,
    uint32_t load, uint32_t store, SglHandle query, uint32_t start, uint32_t end);
void sgl_write_texture(SglHandle queue, SglHandle texture, uint32_t x, uint32_t y, uint32_t layer,
    uint32_t w, uint32_t h, uint32_t bytes_per_row, const uint8_t *data, size_t length);
SglHandle sgl_sampler_filter(SglHandle device, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t anisotropy);
SglHandle sgl_pipeline_ex(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
    const uint32_t *targets, size_t target_words, uint32_t samples, uint32_t depth,
    const uint8_t *overrides, size_t length, const uint32_t *attribs, size_t count);
SglHandle sgl_begin_mrt(SglHandle encoder, const SglHandle *views, size_t count,
    const uint32_t *ops, size_t op_count, const float *clears, size_t clear_count,
    SglHandle depth, uint32_t depth_load, uint32_t depth_store);
void sgl_set_viewport(SglHandle pass, float x, float y, float w, float h, float min_depth, float max_depth);
void sgl_set_scissor(SglHandle pass, uint32_t x, uint32_t y, uint32_t w, uint32_t h);
void sgl_draw_vertices(SglHandle pass, uint32_t first, uint32_t count);
void sgl_set_pipeline(SglHandle pass, SglHandle pipeline);
void sgl_set_group(SglHandle pass, uint32_t slot, SglHandle group);
void sgl_set_group_dynamic(SglHandle pass, uint32_t slot, SglHandle group, const uint32_t *offsets, size_t count);
void sgl_vertex(SglHandle pass, uint32_t slot, SglHandle buffer);
void sgl_index(SglHandle pass, SglHandle buffer);
void sgl_draw(SglHandle pass, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first_instance);
void sgl_end(SglHandle pass);
void sgl_release(uint32_t kind, SglHandle handle);
void sgl_retain(uint32_t kind, SglHandle handle);
void sgl_retain_view(SglHandle view);
SglHandle sgl_texture_ex(uint64_t device, uint32_t w, uint32_t h, uint32_t layers, uint32_t mips, uint32_t format, uint32_t samples, uint32_t usage);
SglHandle sgl_view_mip(uint64_t texture, uint32_t base_layer, uint32_t layers, uint32_t base_mip, uint32_t mips, uint32_t format);
SglHandle sgl_layout_ex(uint64_t device, const uint32_t *words, size_t words_len);
SglHandle sgl_compute_pipeline(uint64_t device, uint64_t shader, uint64_t layout0, uint64_t layout1, const uint8_t *entry, size_t entry_len, const uint8_t *overrides, size_t overrides_len);
SglHandle sgl_begin_compute(uint64_t encoder, uint64_t query, uint32_t start, uint32_t end);
void sgl_set_compute_pipeline(uint64_t pass, uint64_t pipeline);
void sgl_set_compute_group(uint64_t pass, uint32_t slot, uint64_t group);
void sgl_set_compute_group_dynamic(uint64_t pass, uint32_t slot, uint64_t group, const uint32_t *offsets, size_t count);
void sgl_dispatch(uint64_t pass, uint32_t x, uint32_t y, uint32_t z);
void sgl_dispatch_indirect(uint64_t pass, uint64_t buffer, uint64_t offset);
void sgl_end_compute(uint64_t pass);
void sgl_copy_texture(uint64_t encoder, uint64_t src_tex, uint32_t src_mip, uint32_t src_layer, uint64_t dst_tex, uint32_t dst_mip, uint32_t dst_layer, uint32_t w, uint32_t h, uint32_t layers);
void sgl_clear_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset, uint64_t size);
uint64_t sgl_texture_3d(uint64_t device, uint32_t w, uint32_t h, uint32_t d, uint32_t mips, uint32_t format, uint32_t usage);
uint64_t sgl_view_ex(uint64_t texture, uint32_t dim, uint32_t base_layer, uint32_t layers, uint32_t base_mip, uint32_t mips, uint32_t format, uint32_t aspect);
uint64_t sgl_sampler_ex(uint64_t device, uint32_t linear, uint32_t mip_linear, uint32_t compare, uint32_t addr_u, uint32_t addr_v, uint32_t addr_w, uint32_t anisotropy);
uint64_t sgl_sampler_material(uint64_t device, uint32_t mag, uint32_t min, uint32_t mip, uint32_t addr_u, uint32_t addr_v, uint32_t anisotropy);
void sgl_write_texture_3d(uint64_t queue, uint64_t texture, uint32_t x, uint32_t y, uint32_t z, uint32_t mip, uint32_t w, uint32_t h, uint32_t d, uint32_t bytes_per_row, uint32_t rows_per_image, const uint8_t *data, size_t data_len);
void sgl_write_offset(uint64_t queue, uint64_t buffer, uint64_t offset, const uint8_t *data, size_t data_len);
void sgl_copy_buffer(uint64_t encoder, uint64_t src, uint64_t src_offset, uint64_t dst, uint64_t dst_offset, uint64_t size);
void sgl_copy_texture_to_buffer(uint64_t encoder, uint64_t src_tex, uint32_t mip, uint32_t layer, uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint64_t dst_buf, uint64_t offset, uint32_t bytes_per_row, uint32_t rows_per_image);
void sgl_draw_indexed_indirect(uint64_t pass, uint64_t buffer, uint64_t offset);
void sgl_draw_indirect(uint64_t pass, uint64_t buffer, uint64_t offset);
void sgl_draw_indexed(uint64_t pass, uint32_t count, uint32_t instances, uint32_t first_index, int32_t base_vertex, uint32_t first_instance);
void sgl_index_ex(uint64_t pass, uint64_t buffer, uint64_t offset, uint64_t size, uint32_t u32_indices);
void sgl_vertex_ex(uint64_t pass, uint32_t slot, uint64_t buffer, uint64_t offset, uint64_t size);
void sgl_set_stencil_ref(uint64_t pass, uint32_t ref_val);
void sgl_set_blend_constant(uint64_t pass, float r, float g, float b, float a);
uint64_t sgl_group_ex(uint64_t device, uint64_t layout, const uint64_t *words, size_t words_len);
uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *entry, size_t entry_len, const uint8_t *overrides, size_t overrides_len);
uint64_t sgl_pipeline_3d(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len, const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len, const uint8_t *overrides, size_t overrides_len, const uint32_t *attribs, size_t attribs_len);
uint64_t sgl_begin_render_3d(uint64_t encoder, const uint64_t *views, size_t views_len, const uint64_t *resolves, size_t resolves_len, const uint32_t *ops, size_t ops_len, const float *clears, size_t clears_len, uint64_t depth_view, const uint32_t *depth_ops, size_t depth_ops_len, float depth_clear, uint32_t stencil_clear, uint64_t query, uint32_t start, uint32_t end);
uint32_t sgl_r3d_validate(uint32_t kind, uint32_t tier, const uint8_t *prefix, size_t prefix_len, const uint8_t *source, size_t source_len, const uint8_t *programs, size_t programs_len, const uint8_t *inputs, size_t inputs_len, uint8_t *out, size_t out_len);
