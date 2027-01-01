// SPDX-License-Identifier: MIT OR Apache-2.0
// Test host. Capture descriptors and the actual data sent across driver.h.
// Self-contained (no ../ includes) and dynamically sized for full 3D scenes.
#include "descriptors.h"
#include <assert.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint64_t texture;
    uint32_t width, height, format, x, y, w, h, pitch;
    uint8_t pixel[4];
    uint32_t z, mip, depth, rows;
} Upload;
typedef struct {
    uint64_t view;
    uint32_t targets, load, draws;
    float clear[4], viewport[4];
} Pass;
typedef struct {
    uint64_t depth, resolve, query;
    uint32_t start, end, read_only, stencil_clear;
    float depth_clear;
    uint32_t depth_load, dispatches;
} Pass3D;
typedef struct {
    uint32_t blend, mask, first, count, instances, clip[4];
    uint64_t indirect, offset;
    uint32_t indexed, stencil;
    uint64_t pipeline, instances_buffer, positions, position_offset, position_bytes, indices, index_offset, index_bytes, frame_group;
} Draw;
typedef struct {
    Draw *items;
    uint32_t cap;
} DrawList;
typedef struct {
    uint32_t kind, refs, writes, width, height, format, blend, mask, usage, cull;
    uint64_t size;
    uint32_t mip, mips, layers, base, entry_count, dimension;
    uint32_t binding_nums[MAX_LAYOUT_ENTRIES];
    union {
        uint64_t bindings[MAX_LAYOUT_ENTRIES];
        uint32_t words[MAX_LAYOUT_ENTRIES * 2];
    };
} Resource;

typedef struct {
    uint64_t pipeline, group, indirect, offset, query;
    uint32_t start, end, x, y, z;
    uint64_t group1, group2, group3;
    uint32_t copies;
} Dispatch;
typedef struct {
    uint64_t src, dst;
    uint32_t sm, sl, dm, dl, w, h, layers;
    uint64_t src_offset, dst_offset, size;
    uint32_t x, y, pitch, rows;
} CopyRegion;
typedef struct { uint64_t buffer, offset, size; } Clear;

typedef struct {
    uint64_t scaler, color, depth, motion, output;
    float jitter[2], scale[2];
    uint32_t reset;
} MetalFxEncode;

static _Thread_local struct {
    MetalFxEncode metalfx;
    int fail_metalfx;
    Dispatch *dispatch;
    uint32_t dispatch_cap;
    Dispatch compute;
    Clear *clear;
    uint32_t clear_cap;
    CopyRegion *copy;
    uint32_t copy_cap;
    uint32_t dispatches, clears, copies, compact;
    uint64_t *groups;
    Resource *objects;
    uint32_t objects_cap;
    uint32_t created, resources, released, uploads, writes, total_draws, passes;
    uint32_t accel_builds, blas_builds, tlas_instances, ray_maps_groups, metalfx_encodes;
    uint64_t upload_bytes, buffer_bytes, max_buffer, limits[32];
    uint32_t override_limits, fail_at;
    uint32_t offsets[64], offset_count;
    struct { uint8_t *source; size_t len; } expected[2];
    size_t pending;
    Upload upload;
    Pass *pass;
    Pass3D *pass3d;
    DrawList *pass_draws;
    uint32_t pass_cap;
    float constant[4];
    Draw current;
    float vertices[512], uniforms[532];
} logbook;

static void *grow_zero(void *ptr, uint32_t *cap, uint32_t need, size_t elem_size) {
    if (need <= *cap) return ptr;
    uint32_t next = *cap ? *cap : 64;
    while (next < need) {
        assert(next <= UINT32_MAX / 2);
        next *= 2;
    }
    void *grown = realloc(ptr, (size_t)next * elem_size);
    assert(grown != NULL);
    memset((uint8_t *)grown + (size_t)(*cap) * elem_size, 0, (size_t)(next - *cap) * elem_size);
    *cap = next;
    return grown;
}

static void ensure_object(uint32_t id) {
    if (id < logbook.objects_cap) return;
    uint32_t next = logbook.objects_cap ? logbook.objects_cap : 1024;
    while (next <= id) {
        assert(next <= UINT32_MAX / 2);
        next *= 2;
    }
    Resource *grown = realloc(logbook.objects, (size_t)next * sizeof *grown);
    assert(grown != NULL);
    memset(grown + logbook.objects_cap, 0, (size_t)(next - logbook.objects_cap) * sizeof *grown);
    logbook.objects = grown;
    logbook.objects_cap = next;
}

static uint32_t alloc_pass(void) {
    uint32_t idx = logbook.passes++;
    if (idx >= logbook.pass_cap) {
        uint32_t old_cap = logbook.pass_cap;
        uint32_t next = old_cap ? old_cap * 2 : 64;
        while (next <= idx) {
            assert(next <= UINT32_MAX / 2);
            next *= 2;
        }
        Pass *p = realloc(logbook.pass, (size_t)next * sizeof *p);
        Pass3D *p3 = realloc(logbook.pass3d, (size_t)next * sizeof *p3);
        uint64_t *g = realloc(logbook.groups, (size_t)next * sizeof *g);
        DrawList *dl = realloc(logbook.pass_draws, (size_t)next * sizeof *dl);
        assert(p && p3 && g && dl);
        memset(p + old_cap, 0, (size_t)(next - old_cap) * sizeof *p);
        memset(p3 + old_cap, 0, (size_t)(next - old_cap) * sizeof *p3);
        memset(g + old_cap, 0, (size_t)(next - old_cap) * sizeof *g);
        memset(dl + old_cap, 0, (size_t)(next - old_cap) * sizeof *dl);
        logbook.pass = p;
        logbook.pass3d = p3;
        logbook.groups = g;
        logbook.pass_draws = dl;
        logbook.pass_cap = next;
    }
    logbook.pass[idx] = (Pass){0};
    logbook.pass3d[idx] = (Pass3D){0};
    logbook.groups[idx] = 0;
    return idx;
}

static Draw *alloc_draw(uint32_t pass_idx) {
    Pass *p = &logbook.pass[pass_idx];
    DrawList *dl = &logbook.pass_draws[pass_idx];
    uint32_t j = p->draws++;
    ++logbook.total_draws;
    dl->items = grow_zero(dl->items, &dl->cap, j + 1, sizeof *dl->items);
    return &dl->items[j];
}

void record_reset(uint64_t max_buffer) {
    while (logbook.pending) free(logbook.expected[--logbook.pending].source);
    logbook.dispatches = 0;
    logbook.clears = 0;
    logbook.copies = 0;
    logbook.compact = 0;
    logbook.created = 0;
    logbook.resources = 0;
    logbook.released = 0;
    logbook.uploads = 0;
    logbook.writes = 0;
    logbook.total_draws = 0;
    logbook.upload_bytes = 0;
    logbook.buffer_bytes = 0;
    logbook.passes = 0;
    logbook.accel_builds = 0;
    logbook.blas_builds = 0;
    logbook.tlas_instances = 0;
    logbook.ray_maps_groups = 0;
    logbook.metalfx_encodes = 0;
    logbook.metalfx = (MetalFxEncode){0};
    logbook.fail_metalfx = 0;
    logbook.max_buffer = max_buffer;
    memset(logbook.limits, 0, sizeof logbook.limits);
    logbook.override_limits = 0;
    logbook.fail_at = 0;
    memset(logbook.offsets, 0, sizeof logbook.offsets);
    logbook.offset_count = 0;
    logbook.upload = (Upload){0};
    logbook.compute = (Dispatch){0};
    logbook.current = (Draw){0};
    memset(logbook.constant, 0, sizeof logbook.constant);
    memset(logbook.vertices, 0, sizeof logbook.vertices);
    memset(logbook.uniforms, 0, sizeof logbook.uniforms);
}
void record_fail_at(uint32_t index) { logbook.fail_at = index; }
uint32_t record_offset_count(void) { return logbook.offset_count; }
uint32_t record_dynamic_offset(uint32_t i) { return i < logbook.offset_count ? logbook.offsets[i] : 0; }
static int fail_creation(void) {
    if (logbook.created + 1 != logbook.fail_at) return 0;
    logbook.fail_at = 0;
    return 1;
}
void record_compact(uint32_t enabled) { logbook.compact = enabled; }
uint32_t record_resources(void) { return logbook.resources; }
uint32_t record_created(void) { return logbook.created; }
uint32_t record_released(void) { return logbook.released; }
uint32_t record_uploads(void) { return logbook.uploads; }
uint64_t record_upload_bytes(void) { return logbook.upload_bytes; }
uint64_t record_buffer_bytes(void) { return logbook.buffer_bytes; }
uint32_t record_writes(void) { return logbook.writes; }
// Include retired resources so a replacement cannot hide a duplicate allocation.
uint32_t record_buffers(uint64_t size) {
    uint32_t count = 0;
    for (uint32_t i = 1; i <= logbook.created; ++i) {
        const Resource *r = &logbook.objects[i];
        if (r->kind == 1 && r->size == size) ++count;
    }
    return count;
}
uint32_t record_volume_textures(void) {
    uint32_t count = 0;
    for (uint32_t i = 1; i <= logbook.created; ++i) {
        const Resource *r = &logbook.objects[i];
        if (r->kind == 4 && r->dimension == 3) ++count;
    }
    return count;
}
uint32_t record_textures(uint32_t width, uint32_t height, uint32_t format) {
    uint32_t count = 0;
    for (uint32_t i = 1; i <= logbook.created; ++i) {
        const Resource *r = &logbook.objects[i];
        if (r->kind == 4 && r->width == width && r->height == height && r->format == format) ++count;
    }
    return count;
}
uint32_t record_draws(void) { return logbook.total_draws; }
void record_upload(Upload *out) { *out = logbook.upload; }
uint32_t record_passes(void) { return logbook.passes; }
void record_pass_3d(uint32_t i, Pass3D *out) { assert(i < logbook.passes); *out = logbook.pass3d[i]; }
void record_pass(uint32_t i, Pass *out) { assert(i < logbook.passes); *out = logbook.pass[i]; }
void record_draw(uint32_t i, uint32_t j, Draw *out) {
    assert(i < logbook.passes && j < logbook.pass[i].draws);
    *out = logbook.pass_draws[i].items[j];
}
float record_vertex(uint32_t i) { assert(i < 512); return logbook.vertices[i]; }
float record_uniform(uint32_t i) { assert(i < 532); return logbook.uniforms[i]; }
uint32_t record_accel_builds(void) { return logbook.accel_builds; }
uint32_t record_blas_builds(void) { return logbook.blas_builds; }
uint32_t record_tlas_instances(void) { return logbook.tlas_instances; }
uint32_t record_ray_maps_groups(void) { return logbook.ray_maps_groups; }
void record_last_metalfx(MetalFxEncode *out) { *out = logbook.metalfx; }
void record_fail_metalfx_encode(void) { logbook.fail_metalfx = 1; }
uint32_t record_metalfx_encodes(void) { return logbook.metalfx_encodes; }

static uint64_t create(uint32_t kind) {
    // Command pass handles exist only between begin and end.
    if (kind != 10 && kind != 11) ++logbook.resources;
    uint32_t id = ++logbook.created;
    ensure_object(id);
    logbook.objects[id] = (Resource){.kind = kind, .refs = 1};
    return id;
}
static Resource *live(uint64_t id, uint32_t kind) {
    assert(id && id <= logbook.created);
    Resource *r = &logbook.objects[id];
    assert(r->kind == kind && r->refs);
    return r;
}
void sgl_release(uint32_t kind, uint64_t id) {
    if (!--live(id, kind)->refs) ++logbook.released;
}
void sgl_retain(uint32_t kind, uint64_t id) {
    if (id) ++live(id, kind)->refs;
}
void sgl_retain_view(uint64_t id) { ++live(id, 3)->refs; }
uint64_t sgl_limit(uint64_t device, uint32_t which) {
    (void)device;
    if (which >= 32) return 0;
    if (logbook.override_limits & (1u << which)) return logbook.limits[which];
    if (which >= 16) return 0;
    if (which >= 6) {
        static const uint32_t defaults[] = {16,4,65535,0,0,0,0,2048,256,64};
        return defaults[which-6];
    }
    if (which == 4) return 8;
    if (which == 5) return 1;
    return which == 3 ? logbook.compact : which ? logbook.max_buffer : 2048;
}
uint64_t sgl_buffer(uint64_t device, uint64_t size, uint32_t usage) {
    (void)device;
    assert(size <= logbook.max_buffer);
    if (fail_creation()) return 0;
    uint64_t id = create(1);
    logbook.objects[id].size = size;
    logbook.objects[id].usage = usage;
    return id;
}
void sgl_write(uint64_t q, uint64_t id, const uint8_t *bytes, size_t n) {
    (void)q;
    if (!bytes || !n) return;
    Resource *r = live(id, 1);
    assert(n <= r->size);
    logbook.buffer_bytes += n;
    ++logbook.writes;
    ++r->writes;
    memcpy(r->words, bytes, n < sizeof r->words ? n : sizeof r->words);
    if ((r->usage & 64) && n <= sizeof logbook.uniforms) memcpy(logbook.uniforms, bytes, n);
}
void sgl_rows(uint64_t q, uint64_t id, const float (*rows)[4], size_t n) {
    (void)q;
    if (!rows || !n || n > SIZE_MAX / 16) return;
    Resource *r = live(id, 1);
    if (n > r->size / 16 || ((r->usage & 64) && n > sizeof logbook.uniforms / 16)) return;
    logbook.buffer_bytes += n * 16;
    ++logbook.writes;
    ++r->writes;
    if (r->usage & 32) memcpy(logbook.vertices, rows, n > 128 ? sizeof logbook.vertices : n * 16);
    if (r->usage & 64 && n > 4) {
        memcpy(logbook.uniforms, rows, n * 16);
    }
}
uint64_t sgl_texture(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t format, uint32_t samples, uint32_t usage) {
    return sgl_texture_ex(d, w, h, layers, 1, format, samples, usage);
}
uint64_t sgl_texture_ex(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t mips, uint32_t format, uint32_t samples, uint32_t usage) {
    (void)d; (void)samples;
    if (fail_creation()) return 0;
    uint64_t id = create(4);
    Resource *r = live(id, 4);
    r->mips = mips;
    r->layers = layers;
    r->usage = usage;
    r->width = w;
    r->height = h;
    r->format = format;
    return id;
}
uint64_t sgl_view(uint64_t texture, uint32_t base, uint32_t layers) {
    return sgl_view_mip(texture, base, layers, 0, live(texture, 4)->mips, 0);
}
uint64_t sgl_view_mip(uint64_t texture, uint32_t base, uint32_t layers, uint32_t mip, uint32_t mips, uint32_t format) {
    Resource *r = live(texture, 4);
    if (!mips || mip > r->mips || mips > r->mips-mip || base > r->layers ||
        (layers ? layers : 1) > r->layers-base) return 0;
    uint32_t tex_format = r->format;
    if (fail_creation()) return 0;
    uint64_t id = create(3);
    logbook.objects[id].base = base;
    logbook.objects[id].layers = layers;
    logbook.objects[id].mip = mip;
    logbook.objects[id].mips = mips;
    logbook.objects[id].format = format ? format : tex_format;
    return id;
}
void sgl_write_texture(uint64_t q, uint64_t texture, uint32_t x, uint32_t y, uint32_t layer,
                       uint32_t w, uint32_t h, uint32_t pitch, const uint8_t *data, size_t length) {
    (void)q;
    if (!data || !length) return;
    Resource *r = live(texture, 4);
    if (x > r->width || w > r->width-x || y > r->height || h > r->height-y) return;
    memcpy(r->words, data, length < sizeof r->words ? length : sizeof r->words);
    ++logbook.uploads;
    logbook.upload_bytes += length;
    logbook.upload = (Upload){texture, r->width, r->height, r->format, x, y, w, h, pitch, {0},layer,0,1,0};
    memcpy(logbook.upload.pixel, data, length < 4 ? length : 4);
}
uint64_t sgl_sampler(uint64_t d, uint32_t compare, uint32_t repeat, uint32_t aniso) {
    (void)d; (void)compare; (void)repeat; (void)aniso;
    return create(2);
}
uint64_t sgl_sampler_filter(uint64_t d, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t aniso) {
    if (fail_creation()) return 0;
    (void)d; (void)linear; (void)compare; (void)repeat; (void)aniso;
    return create(2);
}
// Compare whole module submissions at the driver boundary. A displacement
// pass submits the custom program and the built-in leaf update together.
void record_expect_shader(const uint8_t *source, size_t n) {
    if (!source || !n || logbook.pending >= 2) abort();
    size_t i = logbook.pending++;
    logbook.expected[i].source = malloc(n);
    if (!logbook.expected[i].source) abort();
    memcpy(logbook.expected[i].source, source, n);
    logbook.expected[i].len = n;
}
uint32_t record_shader_received(void) { return !logbook.pending; }
// Opaque identities suffice for recording. Never open a shader pack in tests.
uint64_t sgl_shader_asset(const uint8_t *key, size_t n, uint8_t *out, size_t capacity) {
    if (!key || !n) return 0;
    if (out && capacity >= n) memcpy(out, key, n);
    return n;
}
uint64_t sgl_shader(uint64_t d, const uint8_t *source, size_t n) {
    if (fail_creation()) return 0;
    (void)d;
    if (!source || !n) return 0;
    if (logbook.pending) {
        if (n != logbook.expected[0].len || memcmp(logbook.expected[0].source, source, n)) return 0;
        free(logbook.expected[0].source);
        if (--logbook.pending) logbook.expected[0] = logbook.expected[1];
    }
    return create(5);
}
uint64_t sgl_layout(uint64_t d, const uint32_t *words, size_t n) { (void)d; return (!words && n) || fail_creation() ? 0 : create(6); }
static uint64_t group_entries(uint64_t layout, const uint64_t *words, size_t n, size_t stride) {
    if ((!words && n) || n % stride || n / stride > MAX_LAYOUT_ENTRIES) return 0;
    Resource *desc = live(layout, 6);
    if (desc->size && desc->entry_count != n / stride) return 0;
    uint64_t id = create(7);
    desc = live(layout, 6);
    Resource *grp = &logbook.objects[id];
    grp->entry_count = (uint32_t)(n / stride);
    for (size_t i = 0, idx = 0; i < n; i += stride, ++idx) {
        uint32_t bnum = (uint32_t)words[i];
        uint32_t entry_kind = (uint32_t)words[i+1];
        uint32_t obj_kind = entry_kind == 4 ? 13u : entry_kind;
        Resource *bound = live(words[i+2], obj_kind);
        if (desc->size) {
            uint32_t kind = 0, fmt = 0;
            for (uint32_t k = 0; k < desc->entry_count; ++k) {
                if (desc->binding_nums[k] == bnum) {
                    kind = desc->words[2*k];
                    fmt = desc->words[2*k+1];
                    break;
                }
            }
            assert(kind);
            if (storage_kind(kind)) assert(fmt == bound->format);
            if (kind == 11 || kind == 23) assert(bound->format == 6 || bound->format == 23);
            if (kind == 1 || kind == 28) assert(bound->usage & 64);
            if (kind == 2 || kind == 8) assert(bound->usage & 128);
            if (kind == 30) assert(entry_kind == 4);
        }
        if (stride == 5 && words[i+1] == 1) {
            assert(words[i+3] <= bound->size && words[i+4] <= bound->size - words[i+3]);
        }
        grp->binding_nums[idx] = bnum;
        grp->bindings[idx] = words[i+2];
    }
    return id;
}
uint64_t sgl_pipeline(uint64_t d, uint64_t shader, uint64_t l0, uint64_t l1, const uint8_t *vs, size_t nv,
                      const uint8_t *fs, size_t nf, uint32_t format, uint32_t samples, uint32_t depth,
                      uint32_t blend, const uint8_t *name, size_t name_len, const uint32_t *attrs, size_t n) {
    (void)d; (void)shader; (void)l0; (void)l1; (void)format; (void)samples; (void)depth;
    if (blend > 3 || (!vs && nv) || (!fs && nf) || (!name && name_len) || (!attrs && n)) return 0;
    uint64_t id = create(8);
    logbook.objects[id].blend = blend;
    return id;
}
uint64_t sgl_pipeline_ex(uint64_t d, uint64_t shader, uint64_t l0, uint64_t l1, const uint8_t *vs, size_t nv,
                         const uint8_t *fs, size_t nf, const uint32_t *targets, size_t words, uint32_t samples,
                         uint32_t depth, const uint8_t *overrides, size_t length, const uint32_t *attrs, size_t n) {
    if (fail_creation()) return 0;
    (void)d; (void)shader; (void)l0; (void)l1; (void)samples; (void)depth;
    if ((!vs && nv) || (!fs && nf) || !valid_targets(targets, words, false) ||
        (!overrides && length) || (!attrs && n)) return 0;
    uint64_t id = create(8);
    logbook.objects[id].format = targets[0];
    logbook.objects[id].blend = targets[1];
    logbook.objects[id].mask = targets[2];
    return id;
}
uint64_t sgl_begin(uint64_t e, uint64_t color, uint64_t depth, uint64_t resolve, uint32_t load, uint32_t store,
                   uint64_t query, uint32_t start, uint32_t end) {
    (void)e; (void)store;
    uint32_t idx = alloc_pass();
    Pass *p = &logbook.pass[idx];
    p->view = color;
    p->targets = color ? 1 : 0;
    p->load = load;
    Pass3D *extra = &logbook.pass3d[idx];
    extra->depth = depth;
    extra->resolve = resolve;
    extra->query = query;
    extra->start = start;
    extra->end = end;
    logbook.current = (Draw){0};
    return create(10);
}
uint64_t sgl_begin_mrt(uint64_t e, const uint64_t *views, size_t n, const uint32_t *ops, size_t no,
                       const float *clears, size_t nc, uint64_t depth, uint32_t load, uint32_t store) {
    (void)e; (void)depth; (void)load; (void)store;
    if (!views || !ops || !clears || !n || n > 4 || no != n*2 || nc != n*4) return 0;
    uint32_t idx = alloc_pass();
    Pass *p = &logbook.pass[idx];
    p->view = views[0];
    p->targets = (uint32_t)n;
    p->load = ops[0];
    memcpy(p->clear, clears, sizeof p->clear);
    logbook.current = (Draw){0};
    return create(10);
}
void sgl_set_pipeline(uint64_t pass, uint64_t id) {
    (void)pass;
    Resource *r = live(id, 8);
    logbook.current.pipeline = id;
    logbook.current.blend = r->blend;
    logbook.current.mask = r->mask;
}
void sgl_set_group_dynamic(uint64_t pass, uint32_t slot, uint64_t group, const uint32_t *offsets, size_t count) {
    if ((!offsets && count) || count > MAX_LAYOUT_ENTRIES) return;
    sgl_set_group(pass, slot, group);
    logbook.offset_count = (uint32_t)count;
    if (count) memcpy(logbook.offsets, offsets, count * sizeof *offsets);
}
void sgl_set_group(uint64_t pass, uint32_t slot, uint64_t group) {
    (void)pass;
    live(group, 7);
    assert(logbook.passes > 0);
    logbook.groups[logbook.passes-1] = group;
    if (slot == 0) logbook.current.frame_group = group;
}
void sgl_vertex(uint64_t pass, uint32_t slot, uint64_t buffer) { (void)pass; (void)slot; live(buffer, 1); }
void sgl_index(uint64_t pass, uint64_t buffer) { (void)pass; live(buffer, 1); }
void sgl_set_viewport(uint64_t pass, float x, float y, float w, float h, float min, float max) {
    (void)pass; (void)min; (void)max;
    assert(logbook.passes > 0);
    memcpy(logbook.pass[logbook.passes-1].viewport, (float[]){x,y,w,h}, 4*sizeof(float));
}
void sgl_set_scissor(uint64_t pass, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    (void)pass;
    memcpy(logbook.current.clip, (uint32_t[]){x,y,w,h}, 4*sizeof(uint32_t));
}
void sgl_draw(uint64_t pass, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first) {
    (void)pass;
    assert(logbook.passes > 0);
    uint32_t i = logbook.passes-1;
    Draw d = logbook.current;
    d.indexed = indexed;
    d.first = first;
    d.count = count;
    d.instances = instances;
    *alloc_draw(i) = d;
}
void sgl_draw_vertices(uint64_t pass, uint32_t first, uint32_t count) { sgl_draw(pass, 0, count, 1, first); }
void sgl_draw_indexed(uint64_t pass, uint32_t count, uint32_t instances, uint32_t first_index, int32_t base_vertex, uint32_t first_instance) {
    (void)first_index; (void)base_vertex;
    sgl_draw(pass, 1, count, instances, first_instance);
}
void sgl_end(uint64_t pass) { sgl_release(10, pass); }

uint32_t record_dispatches(void) { return logbook.dispatches; }
void record_dispatch(uint32_t i, Dispatch *out) { assert(i < logbook.dispatches); *out = logbook.dispatch[i]; }
uint32_t record_copies(void) { return logbook.copies; }
void record_copy_region(uint32_t i, CopyRegion *out) { assert(i < logbook.copies); *out = logbook.copy[i]; }
uint32_t record_clears(void) { return logbook.clears; }
void record_clear(uint32_t i, Clear *out) { assert(i < logbook.clears); *out = logbook.clear[i]; }
// Recorded commands retain their binding identities after the caller drops
// its references. IDs are unique until the next recorder reset.
uint64_t record_recorded_binding(uint64_t id, uint32_t i) {
    assert(id && id <= logbook.created && logbook.objects[id].kind == 7);
    Resource *grp = &logbook.objects[id];
    for (uint32_t k = 0; k < grp->entry_count; ++k) {
        if (grp->binding_nums[k] == i) return grp->bindings[k];
    }
    return 0;
}
uint64_t record_bound(uint64_t id, uint32_t i) {
    live(id, 7);
    return record_recorded_binding(id, i);
}
uint32_t record_view_dimension(uint64_t id) { return live(id,3)->dimension; }
uint32_t record_view_layers(uint64_t id) { return live(id,3)->layers; }
uint32_t record_texture_usage(uint64_t id) { return live(id,4)->usage; }
uint32_t record_pipeline_blend(uint64_t id) { return live(id,8)->blend; }
uint32_t record_pipeline_cull(uint64_t id) { return live(id,8)->cull; }
uint32_t record_mip(uint64_t id) { return live(id,3)->mip; }
uint32_t record_mip_count(uint64_t id) { assert(id <= logbook.created); return logbook.objects[id].mips; }
uint32_t record_format(uint64_t id) { assert(id <= logbook.created); return logbook.objects[id].format; }
uint32_t record_texture_word(uint64_t id, uint32_t i) {
    Resource *r = live(id,4);
    assert(i < sizeof r->words / sizeof r->words[0]);
    return r->words[i];
}
uint32_t record_volume_view(uint64_t id) {
    Resource *v = live(id,3);
    return v->dimension == 5 && live(v->bindings[0],4)->dimension == 3;
}
uint32_t record_buffer_writes(uint64_t id) { return live(id,1)->writes; }
uint32_t record_word(uint64_t id, uint32_t i) { assert(i < 64); return live(id,1)->words[i]; }
uint64_t record_render_group(uint32_t i) { assert(i < logbook.passes); return logbook.groups[i]; }

uint64_t sgl_layout_ex(uint64_t d, const uint32_t *words, size_t n) {
    (void)d;
    if (!valid_layout(words,n) || fail_creation()) return 0;
    uint64_t id = create(6);
    Resource *layout = live(id, 6);
    layout->size = n;
    layout->entry_count = (uint32_t)(n / 4);
    for (size_t i = 0, k = 0; i < n; i += 4, ++k) {
        layout->binding_nums[k] = words[i];
        layout->words[2*k] = words[i+2];
        layout->words[2*k+1] = words[i+3];
    }
    return id;
}
uint64_t sgl_compute_pipeline(uint64_t d, uint64_t shader, uint64_t l0, uint64_t l1,
                              const uint8_t *entry, size_t n, const uint8_t *overrides, size_t length) {
    (void)d;
    if (!entry || !n || (!overrides && length)) return 0;
    live(shader, 5);
    live(l0, 6);
    if (l1) live(l1, 6);
    uint64_t id = create(9);
    Resource *pipeline = live(id, 9);
    pipeline->bindings[0] = l0;
    pipeline->bindings[1] = l1;
    return id;
}
uint64_t sgl_begin_compute(uint64_t encoder, uint64_t query, uint32_t start, uint32_t end) {
    (void)encoder;
    logbook.compute = (Dispatch){.query=query, .start=start, .end=end};
    return create(11);
}
void sgl_set_compute_pipeline(uint64_t pass, uint64_t pipeline) {
    live(pass, 11);
    live(pipeline, 9);
    logbook.compute.pipeline = pipeline;
}
void sgl_set_compute_group_dynamic(uint64_t pass, uint32_t slot, uint64_t group, const uint32_t *offsets, size_t count) {
    if ((!offsets && count) || count > MAX_LAYOUT_ENTRIES) return;
    sgl_set_compute_group(pass, slot, group);
    logbook.offset_count = (uint32_t)count;
    if (count) memcpy(logbook.offsets, offsets, count * sizeof *offsets);
}
void sgl_set_compute_group(uint64_t pass, uint32_t slot, uint64_t group) {
    live(pass, 11);
    live(group, 7);
    if (!slot) logbook.compute.group = group;
    else if (slot == 1) logbook.compute.group1 = group;
    else if (slot == 2) logbook.compute.group2 = group;
    else if (slot == 3) logbook.compute.group3 = group;
}
void sgl_dispatch(uint64_t pass, uint32_t x, uint32_t y, uint32_t z) {
    live(pass, 11);
    assert(logbook.compute.pipeline);
    uint32_t idx = logbook.dispatches++;
    logbook.dispatch = grow_zero(logbook.dispatch, &logbook.dispatch_cap, idx + 1, sizeof *logbook.dispatch);
    Dispatch d = logbook.compute;
    d.x = x; d.y = y; d.z = z;
    d.copies = logbook.copies;
    logbook.dispatch[idx] = d;
}
void sgl_dispatch_indirect(uint64_t pass, uint64_t buffer, uint64_t offset) {
    Resource *r = live(buffer, 1);
    assert((r->usage & 256) && offset <= r->size && 12 <= r->size-offset);
    sgl_dispatch(pass, 0, 0, 0);
    Dispatch *d = &logbook.dispatch[logbook.dispatches-1];
    d->indirect = buffer;
    d->offset = offset;
}
void sgl_end_compute(uint64_t pass) { sgl_release(11, pass); }
void sgl_clear_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset, uint64_t size) {
    (void)encoder;
    if (!size) return;
    Resource *r = live(buffer, 1);
    uint64_t actual = size == UINT64_MAX ? (offset <= r->size ? r->size - offset : 0) : size;
    assert((r->usage & 8) && offset <= r->size && actual <= r->size - offset);
    uint32_t idx = logbook.clears++;
    logbook.clear = grow_zero(logbook.clear, &logbook.clear_cap, idx + 1, sizeof *logbook.clear);
    logbook.clear[idx] = (Clear){buffer, offset, actual};
}
static void copy_texture_at(uint64_t encoder, uint64_t src, uint32_t sm, uint32_t sl, uint64_t dst,
                      uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers,
                      uint32_t sx, uint32_t sy, uint32_t dx, uint32_t dy) {
    (void)encoder;
    if (!w || !h || !layers) return;
    Resource *s = live(src,4), *d = live(dst,4);
    assert((s->usage & 1) && (d->usage & 2));
    if (sm >= s->mips || dm >= d->mips || sl > s->layers || layers > s->layers-sl ||
        dl > d->layers || layers > d->layers-dl) return;
    uint32_t sw = s->width >> sm, sh = s->height >> sm, dw = d->width >> dm, dh = d->height >> dm;
    assert((uint64_t)sx + w <= (sw ? sw : 1) && (uint64_t)sy + h <= (sh ? sh : 1));
    assert((uint64_t)dx + w <= (dw ? dw : 1) && (uint64_t)dy + h <= (dh ? dh : 1));
    uint32_t idx = logbook.copies++;
    logbook.copy = grow_zero(logbook.copy, &logbook.copy_cap, idx + 1, sizeof *logbook.copy);
    logbook.copy[idx] = (CopyRegion){.src=src,.dst=dst,.sm=sm,.sl=sl,.dm=dm,.dl=dl,.x=sx,.y=sy,.w=w,.h=h,.layers=layers};
}

void sgl_copy_texture(uint64_t encoder, uint64_t src, uint32_t sm, uint32_t sl, uint64_t dst,
                      uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers) {
    copy_texture_at(encoder, src, sm, sl, dst, dm, dl, w, h, layers, 0, 0, 0, 0);
}

void sgl_copy_texture_region(uint64_t encoder, uint64_t src, uint64_t dst, uint32_t mip, uint32_t sx, uint32_t sy,
                             uint32_t dx, uint32_t dy, uint32_t w, uint32_t h) {
    copy_texture_at(encoder, src, mip, 0, dst, mip, 0, w, h, 1, sx, sy, dx, dy);
}

void record_limit(uint32_t which, uint64_t value) {
    assert(which < 32);
    logbook.limits[which] = value;
    logbook.override_limits |= 1u << which;
}
uint32_t record_binding_kind(uint64_t id, uint32_t binding) {
    Resource *layout = live(id,6);
    for (uint32_t i=0; i<layout->entry_count; ++i)
        if (layout->binding_nums[i] == binding) return layout->words[2*i];
    return 0;
}
static void indirect(uint64_t pass, uint64_t buffer, uint64_t offset, uint32_t indexed) {
    Resource *r = live(buffer,1);
    assert((r->usage & 256) && offset <= r->size && r->size-offset >= (indexed ? 20 : 16));
    sgl_draw(pass,indexed,0,0,0);
    uint32_t i = logbook.passes-1;
    Draw *draw = &logbook.pass_draws[i].items[logbook.pass[i].draws-1];
    draw->indirect = buffer;
    draw->offset = offset;
}

SglHandle sgl_group(SglHandle device, SglHandle layout, const uint64_t *words, size_t count) {
    (void)device;
    if (fail_creation()) return 0;
    return group_entries(layout,words,count,3);
}

uint64_t sgl_group_ex(uint64_t device, uint64_t layout, const uint64_t *words, size_t words_len) {
    (void)device;
    if (!valid_group(words,words_len) || fail_creation()) return 0;
    return group_entries(layout,words,words_len,5);
}

uint64_t sgl_texture_3d(uint64_t device, uint32_t w, uint32_t h, uint32_t d, uint32_t mips, uint32_t format, uint32_t usage) {
    if (!w || !h || !d || !mips || !format || format > 28) return 0;
    uint64_t id = sgl_texture_ex(device,w,h,d,mips,format,1,usage);
    if (id) logbook.objects[id].dimension = 3;
    return id;
}

uint64_t sgl_view_ex(uint64_t texture, uint32_t dim, uint32_t base_layer, uint32_t layers, uint32_t base_mip, uint32_t mips, uint32_t format, uint32_t aspect) {
    if (!valid_view(dim,base_layer,layers,mips,format,aspect)) return 0;
    uint64_t id = sgl_view_mip(texture,base_layer,layers,base_mip,mips,format);
    if (id) {
        logbook.objects[id].dimension = dim;
        logbook.objects[id].bindings[0] = texture;
    }
    return id;
}

uint64_t sgl_sampler_ex(uint64_t device, uint32_t linear, uint32_t mip_linear, uint32_t compare, uint32_t addr_u, uint32_t addr_v, uint32_t addr_w, uint32_t anisotropy) {
    (void)device;
    if (!valid_sampler(linear,mip_linear,compare,addr_u,addr_v,addr_w,anisotropy) || fail_creation()) return 0;
    return create(2);
}

uint64_t sgl_sampler_material(uint64_t device, uint32_t mag, uint32_t min, uint32_t mip, uint32_t addr_u, uint32_t addr_v, uint32_t anisotropy) {
    (void)device;
    if (mag > 1 || min > 1 || mip > 2 || !valid_sampler(mag && min,mip == 2,0,addr_u,addr_v,0,anisotropy) || fail_creation()) return 0;
    return create(2);
}

void sgl_write_texture_3d(uint64_t queue, uint64_t texture, uint32_t x, uint32_t y, uint32_t z, uint32_t mip, uint32_t w, uint32_t h, uint32_t d, uint32_t bytes_per_row, uint32_t rows_per_image, const uint8_t *data, size_t data_len) {
    if (!data || !data_len) return;
    if (!w || !h || !d) return;
    Resource *r = live(texture,4);
    if (!valid_upload(r->format,w,h,d,bytes_per_row,rows_per_image,data_len)) return;
    if (mip >= r->mips || z > r->layers || d > r->layers-z ||
        x > r->width || w > r->width-x || y > r->height || h > r->height-y) return;
    sgl_write_texture(queue,texture,x,y,z,w,h,bytes_per_row,data,data_len);
    logbook.upload.mip = mip;
    logbook.upload.depth = d;
    logbook.upload.rows = rows_per_image;
}

void sgl_write_offset(uint64_t queue, uint64_t buffer, uint64_t offset, const uint8_t *data, size_t data_len) {
    (void)queue;
    if (!data || !data_len) return;
    Resource *r = live(buffer,1);
    assert(offset <= r->size && data_len <= r->size - offset);
    logbook.buffer_bytes += data_len;
    ++logbook.writes;
    ++r->writes;
    if (offset >= sizeof r->words) return;
    size_t room = sizeof r->words - offset;
    memcpy((uint8_t *)r->words + offset,data,data_len < room ? data_len : room);
}

void sgl_copy_buffer(uint64_t encoder, uint64_t src, uint64_t src_offset, uint64_t dst, uint64_t dst_offset, uint64_t size) {
    (void)encoder;
    if (!size) return;
    Resource *s = live(src,1), *d = live(dst,1);
    assert((s->usage & 4) && (d->usage & 8));
    assert(src_offset <= s->size && size <= s->size-src_offset && dst_offset <= d->size && size <= d->size-dst_offset);
    uint32_t idx = logbook.copies++;
    logbook.copy = grow_zero(logbook.copy, &logbook.copy_cap, idx + 1, sizeof *logbook.copy);
    logbook.copy[idx] = (CopyRegion){.src=src,.dst=dst,.src_offset=src_offset,.dst_offset=dst_offset,.size=size};
}

void sgl_copy_texture_to_buffer(uint64_t encoder, uint64_t src_tex, uint32_t mip, uint32_t layer, uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint64_t dst_buf, uint64_t offset, uint32_t bytes_per_row, uint32_t rows_per_image) {
    (void)encoder;
    if (!w || !h) return;
    Resource *s = live(src_tex,4), *d = live(dst_buf,1);
    assert((s->usage & 1) && (d->usage & 8));
    assert(mip < s->mips && layer < s->layers && offset < d->size);
    uint32_t idx = logbook.copies++;
    logbook.copy = grow_zero(logbook.copy, &logbook.copy_cap, idx + 1, sizeof *logbook.copy);
    logbook.copy[idx] = (CopyRegion){.src=src_tex,.dst=dst_buf,.sm=mip,.sl=layer,.x=x,.y=y,
        .w=w,.h=h,.layers=1,.dst_offset=offset,.pitch=bytes_per_row,.rows=rows_per_image};
}

void sgl_draw_indexed_indirect(uint64_t pass, uint64_t buffer, uint64_t offset) {
    indirect(pass,buffer,offset,1);
}

void sgl_draw_indirect(uint64_t pass, uint64_t buffer, uint64_t offset) {
    indirect(pass,buffer,offset,0);
}

void sgl_index_ex(uint64_t pass, uint64_t buffer, uint64_t offset, uint64_t size, uint32_t u32_indices) {
    (void)u32_indices;
    live(pass,10);
    Resource *r = live(buffer,1);
    assert((r->usage & 16) && offset <= r->size && size <= r->size-offset);
    logbook.current.indices = buffer;
    logbook.current.index_offset = offset;
    logbook.current.index_bytes = size;
}

void sgl_vertex_ex(uint64_t pass, uint32_t slot, uint64_t buffer, uint64_t offset, uint64_t size) {
    live(pass,10);
    Resource *r = live(buffer,1);
    assert((r->usage & 32) && offset <= r->size && size <= r->size-offset);
    if (slot == 0) logbook.current.instances_buffer = buffer;
    if (slot == 1) {
        logbook.current.positions = buffer;
        logbook.current.position_offset = offset;
        logbook.current.position_bytes = size;
    }
}

void sgl_set_stencil_ref(uint64_t pass, uint32_t ref_val) {
    live(pass,10);
    logbook.current.stencil = ref_val;
}

void sgl_set_blend_constant(uint64_t pass, float r, float g, float b, float a) {
    live(pass,10);
    memcpy(logbook.constant,(float[]){r,g,b,a},4*sizeof(float));
}

static _Thread_local uint64_t pipeline_creations;
uint64_t sgl_pipeline_creations(void) { return pipeline_creations; }

uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *entry, size_t entry_len, const uint8_t *overrides, size_t overrides_len) {
    (void)device;
    Override entries[32];
    size_t count;
    if (!entry || !entry_len || entry_len > 256 || !valid_layouts(layouts,layouts_len) ||
        !strict_overrides(overrides,overrides_len,entries,&count)) return 0;
    live(shader,5);
    uint64_t id = create(9);
    for (size_t i=0; i<layouts_len; ++i) {
        live(layouts[i],6);
        logbook.objects[id].bindings[i] = layouts[i];
    }
    if (id) ++pipeline_creations;
    return id;
}

uint64_t sgl_pipeline_3d(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len, const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len, const uint8_t *overrides, size_t overrides_len, const uint32_t *attribs, size_t attribs_len) {
    (void)device; (void)vs; (void)fs;
    Override entries[32];
    size_t count;
    if ((!vs && vs_len) || (!fs && fs_len) || !valid_layouts(layouts,layouts_len) ||
        !valid_pipeline(vs_len,fs_len,targets,targets_len,state,state_len,attribs,attribs_len,true) ||
        !strict_overrides(overrides,overrides_len,entries,&count)) return 0;
    live(shader,5);
    for (size_t i=0; i<layouts_len; ++i) live(layouts[i],6);
    if (fail_creation()) return 0;
    uint64_t id = create(8);
    logbook.objects[id].cull = state[2];
    if (targets_len) {
        logbook.objects[id].format = targets[0];
        logbook.objects[id].blend = targets[1];
        logbook.objects[id].mask = targets[2];
    }
    if (id) ++pipeline_creations;
    return id;
}

uint64_t sgl_begin_render_3d(uint64_t encoder, const uint64_t *views, size_t views_len, const uint64_t *resolves, size_t resolves_len, const uint32_t *ops, size_t ops_len, const float *clears, size_t clears_len, uint64_t depth_view, const uint32_t *depth_ops, size_t depth_ops_len, float depth_clear, uint32_t stencil_clear, uint64_t query, uint32_t start, uint32_t end) {
    (void)encoder;
    if ((!resolves && resolves_len) || (!clears && clears_len) ||
        !valid_pass(views,views_len,resolves_len,ops,ops_len,clears_len,depth_view,depth_ops,depth_ops_len,depth_clear)) return 0;
    uint32_t idx = alloc_pass();
    Pass *p = &logbook.pass[idx];
    p->targets = (uint32_t)views_len;
    Pass3D *extra = &logbook.pass3d[idx];
    if (views_len) {
        p->view = views[0];
        p->load = ops[0];
        memcpy(p->clear,clears,sizeof p->clear);
        if (resolves_len) extra->resolve = resolves[0];
    }
    extra->depth = depth_view;
    extra->depth_load = depth_view ? depth_ops[0] : 0;
    extra->dispatches = logbook.dispatches;
    extra->read_only = depth_view ? depth_ops[2] : 0;
    extra->stencil_clear = stencil_clear;
    extra->depth_clear = depth_clear;
    extra->query = query;
    extra->start = start;
    extra->end = end;
    logbook.current = (Draw){0};
    return create(10);
}

uint64_t sgl_layout_ray_maps(uint64_t device, uint32_t slots) {
    (void)device;
    if (!slots || fail_creation()) return 0;
    uint64_t id = create(6);
    logbook.objects[id].layers = slots;
    return id;
}

uint64_t sgl_group_ray_maps(uint64_t device, uint64_t layout, const uint64_t *views, size_t views_len, const uint64_t *samplers, size_t samplers_len) {
    (void)device;
    Resource *l = live(layout, 6);
    if (!views || !samplers || !views_len || (views_len & 1) || samplers_len != 18) return 0;
    if (l->layers && views_len / 2 != l->layers) return 0;
    for (size_t i = 0; i < views_len; ++i) live(views[i], 3);
    for (size_t i = 0; i < samplers_len; ++i) live(samplers[i], 2);
    if (fail_creation()) return 0;
    ++logbook.ray_maps_groups;
    uint64_t id = create(7);
    logbook.objects[id].entry_count = (uint32_t)(views_len / 2);
    return id;
}

uint64_t sgl_blas_create(uint64_t device, const uint32_t *geometries, size_t geom_words, uint32_t flags) {
    (void)device;
    if (!geometries || !geom_words || (geom_words % 3) != 0 || fail_creation()) return 0;
    uint64_t id = create(12);
    logbook.objects[id].usage = flags;
    logbook.objects[id].entry_count = (uint32_t)(geom_words / 3);
    logbook.objects[id].base = 0; // compact_state: 0 = idle, 2 = ready
    return id;
}

void sgl_blas_prepare_compact(uint64_t blas) {
    Resource *r = live(blas, 12);
    if (r->base == 0) r->base = 2; // immediately ready in mock
}

uint32_t sgl_blas_compact_status(uint64_t blas) {
    return live(blas, 12)->base;
}

uint64_t sgl_blas_compact(uint64_t queue, uint64_t blas) {
    (void)queue;
    Resource *r = live(blas, 12);
    if (r->base != 2 || fail_creation()) return 0;
    uint32_t flags = r->usage;
    uint32_t entries = r->entry_count;
    uint64_t id = create(12);
    logbook.objects[id].usage = flags;
    logbook.objects[id].entry_count = entries;
    logbook.objects[id].base = 0;
    return id;
}

uint64_t sgl_tlas_create(uint64_t device, uint32_t max_instances, uint32_t flags) {
    (void)device;
    if (fail_creation()) return 0;
    uint64_t id = create(13);
    logbook.objects[id].layers = max_instances;
    logbook.objects[id].usage = flags;
    return id;
}

void sgl_build_accel(uint64_t encoder, const uint64_t *blas_handles, size_t blas_count, const uint32_t *blas_geom_counts, size_t blas_geom_counts_len, const uint64_t *blas_geom_words, size_t blas_geom_words_len, uint64_t tlas, const uint64_t *tlas_blas, size_t tlas_count, const uint32_t *tlas_meta, size_t tlas_meta_len, const float *tlas_transforms, size_t tlas_transforms_len) {
    (void)encoder;
    if ((!blas_handles && blas_count) || (!blas_geom_counts && blas_geom_counts_len) ||
        (!blas_geom_words && blas_geom_words_len)) return;
    if (blas_count != blas_geom_counts_len || (blas_geom_words_len % 8) != 0) return;
    size_t total_geoms = blas_geom_words_len / 8;
    size_t cursor = 0;
    for (size_t i = 0; i < blas_count; ++i) {
        live(blas_handles[i], 12);
        cursor += blas_geom_counts[i];
    }
    assert(cursor <= total_geoms);
    for (size_t i = 0; i < total_geoms; ++i) {
        const uint64_t *g = blas_geom_words + i * 8;
        live(g[0], 1);
        if (g[4] && g[6]) live(g[4], 1);
    }
    if (tlas) {
        Resource *th = live(tlas, 13);
        if ((!tlas_blas && tlas_count) || (!tlas_meta && tlas_meta_len) ||
            (!tlas_transforms && tlas_transforms_len)) return;
        assert(tlas_meta_len == tlas_count * 2 && tlas_transforms_len == tlas_count * 12);
        assert(tlas_count <= th->layers);
        for (size_t i = 0; i < tlas_count; ++i) live(tlas_blas[i], 12);
        logbook.tlas_instances += (uint32_t)tlas_count;
    }
    if (blas_count || tlas) {
        ++logbook.accel_builds;
        logbook.blas_builds += (uint32_t)blas_count;
    }
}

void sgl_multi_draw_indexed_indirect(uint64_t pass, uint64_t buffer, uint64_t offset, uint32_t count) {
    Resource *r = live(buffer, 1);
    assert((r->usage & 256) && offset <= r->size);
    for (uint32_t i = 0; i < count; ++i) indirect(pass, buffer, offset + (uint64_t)i * 20, 1);
}

void sgl_multi_draw_indirect(uint64_t pass, uint64_t buffer, uint64_t offset, uint32_t count) {
    Resource *r = live(buffer, 1);
    assert((r->usage & 256) && offset <= r->size);
    for (uint32_t i = 0; i < count; ++i) indirect(pass, buffer, offset + (uint64_t)i * 16, 0);
}

uint64_t sgl_metalfx_create(uint64_t device, uint32_t in_w, uint32_t in_h, uint32_t out_w, uint32_t out_h, uint32_t color_fmt, uint32_t depth_fmt, uint32_t motion_fmt, uint32_t out_fmt) {
    (void)device;
    if (!in_w || !in_h || !out_w || !out_h || !color_fmt || !depth_fmt || !motion_fmt || !out_fmt || fail_creation()) return 0;
    uint64_t id = create(14);
    logbook.objects[id].width = out_w;
    logbook.objects[id].height = out_h;
    logbook.objects[id].format = out_fmt;
    return id;
}

uint32_t sgl_metalfx_encode(uint64_t encoder, uint64_t scaler, uint64_t color_tex, uint64_t depth_tex, uint64_t motion_tex, uint64_t out_tex, float jitter_x, float jitter_y, float motion_scale_x, float motion_scale_y, uint32_t reset) {
    (void)encoder;
    logbook.metalfx = (MetalFxEncode){scaler, color_tex, depth_tex, motion_tex, out_tex,
        {jitter_x, jitter_y}, {motion_scale_x, motion_scale_y}, reset};
    live(scaler, 14);
    live(color_tex, 4);
    live(depth_tex, 4);
    live(motion_tex, 4);
    live(out_tex, 4);
    if (logbook.fail_metalfx) { logbook.fail_metalfx = 0; return 0; }
    ++logbook.metalfx_encodes;
    return 1;
}
