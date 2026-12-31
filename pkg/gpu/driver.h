#pragma once
#include <stdint.h>
#include <stddef.h>

// Handles are opaque on 64-bit native hosts and table indices on WebGPU.
// Zero means absent. Release created handles once.
typedef uint64_t SglHandle;
// Format codes: 1 RGBA8, 2 RGBA8 sRGB, 3 BGRA8, 4 BGRA8 sRGB, 5 RGBA16Float, 6 Depth32Float,
// 7 R8Unorm, 8 RG8Uint, 9 R16Float, 10 R32Float, 11 RG16Float, 12 RG32Float,
// 13 RGBA32Float, 14 R32Uint, 15 RG8Unorm, 16 R16Uint, 17 R8Uint.
// limit 0 maxTextureDimension2D, 1 maxBufferSize, 2 maxStorageBufferBindingSize
// 3 adapter-specific texture format features enabled (WebGPU: texture-formats-tier2),
// 4 maxStorageTexturesPerShaderStage, 5 float32-filterable enabled.
// 15 maxColorAttachmentBytesPerSample, 16 depth-clip-control enabled.
// 30 shader target: 0 WebGPU (generated WGSL), 1 Metal, 2 Vulkan, 3 D3D12.
// Native drivers accept tagged Slang, plus their own compiled formats.
uint64_t sgl_limit(SglHandle device, uint32_t which);
SglHandle sgl_buffer(SglHandle device, uint64_t size, uint32_t usage); // WebGPU usage flags
void sgl_write(SglHandle queue, SglHandle buffer, const uint8_t *bytes, size_t length);
void sgl_rows(SglHandle queue, SglHandle buffer, const float (*data)[4], size_t rows);
SglHandle sgl_texture(SglHandle device, uint32_t w, uint32_t h, uint32_t layers, uint32_t format, uint32_t samples, uint32_t usage);
SglHandle sgl_view(SglHandle texture, uint32_t base, uint32_t layers); // 1 = D2, >1 = D2Array, 0 = single-layer D2Array
SglHandle sgl_sampler(SglHandle device, uint32_t compare, uint32_t repeat, uint32_t anisotropy); // linear; repeat enables mip linear
// Immutable host-pack entry. Return the UTF-8 byte count (0 if missing), copying
// only when the entire result fits. No terminator. Query with an empty slice.
uint64_t sgl_shader_asset(const uint8_t *key, size_t len, uint8_t *data, size_t capacity);
SglHandle sgl_shader(SglHandle device, const uint8_t *source, size_t len);
// Layout words per binding: index, visibility (1 vertex 2 fragment 3 both), type
// (1 uniform 2 read-only storage 3 filter sampler 4 comparison sampler 5 float2d 6 float2darray 7 depth2darray)
SglHandle sgl_layout(SglHandle device, const uint32_t *words, size_t count);
// Bind words (u64) per entry: index, kind (1 buffer 2 sampler 3 view), handle
SglHandle sgl_group(SglHandle device, SglHandle layout, const uint64_t *words, size_t count);
// Depth 0 none 1 read-only 2 write 3 write+bias(1,1.2); compare LessEqual.
// Blend 0 none 1 src alpha preserve dst alpha 2 additive. Optional override name (value true).
// Vertex words per attribute: slot, stride, step(0 vertex 1 instance), location, offset,
// format (1 float32x2 2 float32x3 3 float32x4 4 unorm16x4 5 float32 6 uint32). Sorted by slot.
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
// 1..4 triples: format, blend, RGBA bitmask (0 = all). Also allows blend 3
// (premultiplied source-over) and 12 (same RGB, alpha = dst.a * (1 - src.a)).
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
void sgl_set_group_dynamic(SglHandle pass, uint32_t slot, SglHandle group, const uint32_t *offsets, size_t count);
void sgl_vertex(SglHandle pass, uint32_t slot, SglHandle buffer);
void sgl_index(SglHandle pass, SglHandle buffer);
void sgl_draw(SglHandle pass, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first_instance);
void sgl_end(SglHandle pass); // consumes pass
// Kind 1 buffer 2 sampler 3 view 4 texture 5 shader 6 layout 7 group 8 pipeline 9 compute pipeline
void sgl_release(uint32_t kind, SglHandle handle);
void sgl_retain(uint32_t kind, SglHandle handle);
void sgl_retain_view(SglHandle view);

// Extended layouts use [binding, visibility (add 4 compute), type, format].
// Types 1..7 as above, 8 read/write storage, 9 non-filtering sampler,
// 10 unfilterable float2d, 11 depth2d, 12 uint2d, 13 write-only storage2d,
// 14 read-only storage2d, 15 read-write storage2d.
// Only 13..15 and 24..27 take a format. View format 0 inherits the texture format.
// Compute overrides and timestamps follow pipeline_ex and begin respectively.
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
// Copy between single-layer 2D textures at the same mip level.
void sgl_copy_texture_region(uint64_t encoder, uint64_t src, uint64_t dst, uint32_t mip, uint32_t sx, uint32_t sy,
                             uint32_t dx, uint32_t dy, uint32_t w, uint32_t h);
void sgl_copy_texture(uint64_t encoder, uint64_t src_tex, uint32_t src_mip, uint32_t src_layer, uint64_t dst_tex, uint32_t dst_mip, uint32_t dst_layer, uint32_t w, uint32_t h, uint32_t layers);
void sgl_clear_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset, uint64_t size);

// 18..28 RG11B10Ufloat, RGB10A2Unorm, RG32Uint, RGBA32Uint, Stencil8,
// Depth32FloatStencil8, BC7 linear/sRGB, BC6H unsigned, ETC2 RGBA8, ASTC 4x4.
// Limits 6..14 sampled textures, groups, workgroups/dimension, f16, BC,
// ETC2, ASTC, 3D dimension, array layers. Features refer to the device.
// Layout 16..23 float cube/cube-array/3D, unfilterable array, uint array/3D,
// multisampled float/depth. 24..27 storage array write, 3D write/read/both.
// 28 dynamic uniform, 29 unfilterable float 3D.
// Group entries [binding,kind,handle,offset,size], zero
// size binds the remaining bytes. Views 1..5 2D/array/cube/cube-array/3D,
// aspect 0 all 1 depth 2 stencil. Address clamp/repeat/mirror. Compare
// none/le/ge/gt/lt/always/equal. Material mip 0 none 1 nearest 2 linear.
// 3D state [samples,strip,cull(0/front/back),cw,depthFormat,write,compare,
// bias(i32),slope(f32),stencil(off/replace/equal/not-equal)]. Target mask
// is literal. An unused MRT location has target [0,0,0] and view 0.
// Blends 4..10 straight alpha, src-alpha additive, reactive,
// composition, additive replace-alpha, constant mix, multiply by src alpha,
// 11 constant times source with zero destination (both color and alpha).
// Depth ops [] absent or [load,store,readOnly] optionally followed by the
// same stencil triple. Read-only aspects omit their load and store ops.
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
uint64_t sgl_pipeline_creations(void);
uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *entry, size_t entry_len, const uint8_t *overrides, size_t overrides_len);
uint64_t sgl_pipeline_3d(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len, const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len, const uint8_t *overrides, size_t overrides_len, const uint32_t *attribs, size_t attribs_len);
uint64_t sgl_begin_render_3d(uint64_t encoder, const uint64_t *views, size_t views_len, const uint64_t *resolves, size_t resolves_len, const uint32_t *ops, size_t ops_len, const float *clears, size_t clears_len, uint64_t depth_view, const uint32_t *depth_ops, size_t depth_ops_len, float depth_clear, uint32_t stencil_clear, uint64_t query, uint32_t start, uint32_t end);
// Extended hardware capabilities (limits 17..29): ray_maps slots, hw_rt,
// max_blas_prims, max_blas_geoms, max_tlas_insts, max_accel_per_stage,
// candidate_form, subgroups, multi_draw_indirect, max_immediate_size,
// metalfx_supported, rg11b10ufloat_renderable, pipeline_cache.
// Layout kind 30 = acceleration_structure; group kind 4 = TLAS.
// Release kinds: 12 = BLAS, 13 = TLAS, 14 = MetalFX scaler.
uint64_t sgl_layout_ray_maps(uint64_t device, uint32_t slots);
uint64_t sgl_group_ray_maps(uint64_t device, uint64_t layout, const uint64_t *views, size_t views_len, const uint64_t *samplers, size_t samplers_len);
uint64_t sgl_blas_create(uint64_t device, const uint32_t *geometries, size_t geom_words, uint32_t flags);
void sgl_blas_prepare_compact(uint64_t blas);
uint32_t sgl_blas_compact_status(uint64_t blas);
uint64_t sgl_blas_compact(uint64_t queue, uint64_t blas);
uint64_t sgl_tlas_create(uint64_t device, uint32_t max_instances, uint32_t flags);
void sgl_build_accel(uint64_t encoder, const uint64_t *blas_handles, size_t blas_count, const uint32_t *blas_geom_counts, size_t blas_geom_counts_len, const uint64_t *blas_geom_words, size_t blas_geom_words_len, uint64_t tlas, const uint64_t *tlas_blas, size_t tlas_count, const uint32_t *tlas_meta, size_t tlas_meta_len, const float *tlas_transforms, size_t tlas_transforms_len);
void sgl_multi_draw_indexed_indirect(uint64_t pass, uint64_t buffer, uint64_t offset, uint32_t count);
void sgl_multi_draw_indirect(uint64_t pass, uint64_t buffer, uint64_t offset, uint32_t count);
uint64_t sgl_metalfx_create(uint64_t device, uint32_t in_w, uint32_t in_h, uint32_t out_w, uint32_t out_h, uint32_t color_fmt, uint32_t depth_fmt, uint32_t motion_fmt, uint32_t out_fmt);
uint32_t sgl_metalfx_encode(uint64_t encoder, uint64_t scaler, uint64_t color_tex, uint64_t depth_tex, uint64_t motion_tex, uint64_t out_tex, float jitter_x, float jitter_y, float motion_scale_x, float motion_scale_y, uint32_t reset);
