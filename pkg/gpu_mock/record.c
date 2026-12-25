// SPDX-License-Identifier: MIT OR Apache-2.0
// Test host. Capture descriptors and the actual data sent across driver.h.
#include "../gpu/driver.h"
#include <assert.h>
#include <string.h>

typedef struct {
    uint64_t texture;
    uint32_t width, height, format, x, y, w, h, pitch;
    uint8_t pixel[4];
} Upload;
typedef struct {
    uint64_t view;
    uint32_t targets, load, draws;
    float clear[4], viewport[4];
} Pass;
typedef struct {
    uint32_t blend, mask, first, count, instances, clip[4];
} Draw;
typedef struct {
    uint32_t kind, refs, width, height, format, blend, mask, usage;
    uint64_t size;
    uint32_t mip, mips, layers, base, entry_count;
    uint32_t binding_nums[32];
    union {
        uint64_t bindings[32];
        uint32_t words[64];
    };
} Resource;

typedef struct {
    uint64_t pipeline, group, indirect, offset, query;
    uint32_t start, end, x, y, z;
    uint64_t group1;
} Dispatch;
typedef struct {
    uint64_t src, dst;
    uint32_t sm, sl, dm, dl, w, h, layers;
} CopyRegion;
typedef struct { uint64_t buffer, offset, size; } Clear;
static _Thread_local struct {
    Dispatch dispatch[256], compute;
    Clear clear[256];
    CopyRegion copy[64];
    uint32_t dispatches, clears, copies, compact;
    uint64_t groups[64];
    Resource objects[1024];
    uint32_t created, released, uploads, passes;
    uint64_t max_buffer;
    Upload upload;
    Pass pass[64];
    Draw draws[64][64], current;
    float vertices[512], uniforms[532];
} logbook;

void record_reset(uint64_t max_buffer) {
    memset(&logbook, 0, sizeof logbook);
    logbook.max_buffer = max_buffer;
}
void record_compact(uint32_t enabled) { logbook.compact = enabled; }
uint32_t record_created(void) { return logbook.created; }
uint32_t record_released(void) { return logbook.released; }
uint32_t record_uploads(void) { return logbook.uploads; }
void record_upload(Upload *out) { *out = logbook.upload; }
uint32_t record_passes(void) { return logbook.passes; }
void record_pass(uint32_t i, Pass *out) { assert(i < logbook.passes); *out = logbook.pass[i]; }
void record_draw(uint32_t i, uint32_t j, Draw *out) {
    assert(i < logbook.passes && j < logbook.pass[i].draws);
    *out = logbook.draws[i][j];
}
float record_vertex(uint32_t i) { assert(i < 512); return logbook.vertices[i]; }
float record_uniform(uint32_t i) { assert(i < 532); return logbook.uniforms[i]; }

static uint64_t create(uint32_t kind) {
    uint32_t id = ++logbook.created;
    assert(id < 1024);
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
    if (which == 4) return 8;
    if (which == 5) return 1;
    return which == 3 ? logbook.compact : which ? logbook.max_buffer : 2048;
}
uint64_t sgl_buffer(uint64_t device, uint64_t size, uint32_t usage) {
    assert(size <= logbook.max_buffer);
    uint64_t id = create(1);
    logbook.objects[id].size = size;
    logbook.objects[id].usage = usage;
    return id;
}
void sgl_write(uint64_t q, uint64_t id, const uint8_t *bytes, size_t n) {
    Resource *r = live(id, 1);
    assert(n <= r->size);
    memcpy(r->words, bytes, n < sizeof r->words ? n : sizeof r->words);
    if ((r->usage & 64) && n <= sizeof logbook.uniforms) memcpy(logbook.uniforms, bytes, n);
}
void sgl_rows(uint64_t q, uint64_t id, const float (*rows)[4], size_t n) {
    Resource *r = live(id, 1);
    assert(n * 16 <= r->size);
    if (r->usage & 32) memcpy(logbook.vertices, rows, n > 128 ? sizeof logbook.vertices : n * 16);
    if (r->usage & 64 && n > 4) {
        assert(n * 16 <= sizeof logbook.uniforms);
        memcpy(logbook.uniforms, rows, n * 16);
    }
}
uint64_t sgl_texture(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t format, uint32_t samples, uint32_t usage) {
    return sgl_texture_ex(d, w, h, layers, 1, format, samples, usage);
}
uint64_t sgl_texture_ex(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t mips, uint32_t format, uint32_t samples, uint32_t usage) {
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
    assert(mips && mip + mips <= r->mips && base + (layers ? layers : 1) <= r->layers);
    uint64_t id = create(3);
    logbook.objects[id].base = base;
    logbook.objects[id].layers = layers;
    logbook.objects[id].mip = mip;
    logbook.objects[id].mips = mips;
    logbook.objects[id].format = format ? format : r->format;
    return id;
}
void sgl_write_texture(uint64_t q, uint64_t texture, uint32_t x, uint32_t y, uint32_t layer,
                       uint32_t w, uint32_t h, uint32_t pitch, const uint8_t *data, size_t length) {
    Resource *r = live(texture, 4);
    assert(x + w <= r->width && y + h <= r->height && length > 0);
    ++logbook.uploads;
    logbook.upload = (Upload){texture, r->width, r->height, r->format, x, y, w, h, pitch, {0}};
    memcpy(logbook.upload.pixel, data, length < 4 ? length : 4);
}
uint64_t sgl_sampler_filter(uint64_t d, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t aniso) { return create(2); }
uint64_t sgl_shader(uint64_t d, const uint8_t *source, size_t n) { return create(5); }
uint64_t sgl_layout(uint64_t d, const uint32_t *words, size_t n) { return create(6); }
uint64_t sgl_group(uint64_t d, uint64_t layout, const uint64_t *words, size_t n) {
    Resource *desc = live(layout, 6);
    if (desc->size) assert(desc->entry_count == n / 3);
    assert(n / 3 <= 32);
    uint64_t id = create(7);
    Resource *grp = &logbook.objects[id];
    grp->entry_count = (uint32_t)(n / 3);
    for (size_t i = 0, idx = 0; i < n; i += 3, ++idx) {
        uint32_t bnum = (uint32_t)words[i];
        Resource *bound = live(words[i+2], (uint32_t)words[i+1]);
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
            if (kind >= 13) assert(fmt == bound->format);
            if (kind == 11) assert(bound->format == 6);
            if (kind == 1) assert(bound->usage & 64);
            if (kind == 2 || kind == 8) assert(bound->usage & 128);
        }
        grp->binding_nums[idx] = bnum;
        grp->bindings[idx] = words[i+2];
    }
    return id;
}
uint64_t sgl_pipeline_ex(uint64_t d, uint64_t shader, uint64_t l0, uint64_t l1, const uint8_t *vs, size_t nv,
                         const uint8_t *fs, size_t nf, const uint32_t *targets, size_t words, uint32_t samples,
                         uint32_t depth, const uint8_t *overrides, size_t length, const uint32_t *attrs, size_t n) {
    uint64_t id = create(8);
    logbook.objects[id].blend = targets[1];
    logbook.objects[id].mask = targets[2];
    return id;
}
uint64_t sgl_begin_mrt(uint64_t e, const uint64_t *views, size_t n, const uint32_t *ops, size_t no,
                       const float *clears, size_t nc, uint64_t depth, uint32_t load, uint32_t store) {
    assert(logbook.passes < 64 && n > 0 && no == n*2 && nc == n*4);
    Pass *p = &logbook.pass[logbook.passes++];
    p->view = views[0];
    p->targets = (uint32_t)n;
    p->load = ops[0];
    memcpy(p->clear, clears, sizeof p->clear);
    logbook.current = (Draw){0};
    return create(10);
}
void sgl_set_pipeline(uint64_t pass, uint64_t id) {
    Resource *r = live(id, 8);
    logbook.current.blend = r->blend;
    logbook.current.mask = r->mask;
}
void sgl_set_group(uint64_t pass, uint32_t slot, uint64_t group) { live(group, 7); logbook.groups[logbook.passes-1] = group; }
void sgl_vertex(uint64_t pass, uint32_t slot, uint64_t buffer) { live(buffer, 1); }
void sgl_set_viewport(uint64_t pass, float x, float y, float w, float h, float min, float max) {
    memcpy(logbook.pass[logbook.passes-1].viewport, (float[]){x,y,w,h}, 4*sizeof(float));
}
void sgl_set_scissor(uint64_t pass, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    memcpy(logbook.current.clip, (uint32_t[]){x,y,w,h}, 4*sizeof(uint32_t));
}
void sgl_draw(uint64_t pass, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first) {
    uint32_t i = logbook.passes-1;
    Pass *p = &logbook.pass[i];
    assert(p->draws < 64);
    Draw d = logbook.current;
    d.first = first;
    d.count = count;
    d.instances = instances;
    logbook.draws[i][p->draws++] = d;
}
void sgl_draw_vertices(uint64_t pass, uint32_t first, uint32_t count) { sgl_draw(pass, 0, count, 1, first); }
void sgl_end(uint64_t pass) { sgl_release(10, pass); }

uint32_t record_dispatches(void) { return logbook.dispatches; }
void record_dispatch(uint32_t i, Dispatch *out) { assert(i < logbook.dispatches); *out = logbook.dispatch[i]; }
uint32_t record_copies(void) { return logbook.copies; }
void record_copy_region(uint32_t i, CopyRegion *out) { assert(i < logbook.copies); *out = logbook.copy[i]; }
uint32_t record_clears(void) { return logbook.clears; }
void record_clear(uint32_t i, Clear *out) { assert(i < logbook.clears); *out = logbook.clear[i]; }
uint64_t record_bound(uint64_t id, uint32_t i) {
    Resource *grp = live(id, 7);
    for (uint32_t k = 0; k < grp->entry_count; ++k) {
        if (grp->binding_nums[k] == i) return grp->bindings[k];
    }
    return 0;
}
uint32_t record_mip(uint64_t id) { return live(id,3)->mip; }
uint32_t record_mip_count(uint64_t id) { assert(id <= logbook.created); return logbook.objects[id].mips; }
uint32_t record_format(uint64_t id) { assert(id <= logbook.created); return logbook.objects[id].format; }
uint32_t record_word(uint64_t id, uint32_t i) { assert(i < 64); return live(id,1)->words[i]; }
uint64_t record_render_group(uint32_t i) { assert(i < logbook.passes); return logbook.groups[i]; }

uint64_t sgl_layout_ex(uint64_t d, const uint32_t *words, size_t n) {
    if (n % 4 || n > 128) return 0;
    for (size_t i = 0; i < n; i += 4) {
        uint32_t k = words[i+2], f = words[i+3];
        if (!words[i+1] || words[i+1] > 7 || !k || k > 15) return 0;
        if (k >= 13 ? (!f || f > 17 || f == 2 || f == 4 || f == 6) : f != 0) return 0;
        for (size_t j = 0; j < i; j += 4) if (words[i] == words[j]) return 0;
    }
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
    live(shader, 5);
    live(l0, 6);
    if (l1) live(l1, 6);
    if (!n) return 0;
    uint64_t id = create(9);
    Resource *pipeline = live(id, 9);
    pipeline->bindings[0] = l0;
    pipeline->bindings[1] = l1;
    return id;
}
uint64_t sgl_begin_compute(uint64_t encoder, uint64_t query, uint32_t start, uint32_t end) {
    logbook.compute = (Dispatch){.query=query, .start=start, .end=end};
    return create(11);
}
void sgl_set_compute_pipeline(uint64_t pass, uint64_t pipeline) {
    live(pass, 11);
    live(pipeline, 9);
    logbook.compute.pipeline = pipeline;
}
void sgl_set_compute_group(uint64_t pass, uint32_t slot, uint64_t group) {
    live(pass, 11);
    live(group, 7);
    if (!slot) logbook.compute.group = group;
    else if (slot == 1) logbook.compute.group1 = group;
}
void sgl_dispatch(uint64_t pass, uint32_t x, uint32_t y, uint32_t z) {
    live(pass, 11);
    assert(logbook.dispatches < 256 && logbook.compute.pipeline);
    Dispatch d = logbook.compute;
    d.x = x; d.y = y; d.z = z;
    logbook.dispatch[logbook.dispatches++] = d;
}
void sgl_dispatch_indirect(uint64_t pass, uint64_t buffer, uint64_t offset) {
    Resource *r = live(buffer, 1);
    assert((r->usage & 256) && offset + 12 <= r->size);
    sgl_dispatch(pass, 0, 0, 0);
    Dispatch *d = &logbook.dispatch[logbook.dispatches-1];
    d->indirect = buffer;
    d->offset = offset;
}
void sgl_end_compute(uint64_t pass) { sgl_release(11, pass); }
void sgl_clear_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset, uint64_t size) {
    if (!size) return;
    Resource *r = live(buffer, 1);
    uint64_t actual = size == UINT64_MAX ? (offset <= r->size ? r->size - offset : 0) : size;
    assert(logbook.clears < 256 && (r->usage & 8) && offset <= r->size && actual <= r->size - offset);
    logbook.clear[logbook.clears++] = (Clear){buffer, offset, actual};
}
void sgl_copy_texture(uint64_t encoder, uint64_t src, uint32_t sm, uint32_t sl, uint64_t dst,
                      uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers) {
    if (!w || !h || !layers) return;
    Resource *s = live(src,4), *d = live(dst,4);
    assert(logbook.copies < 64 && (s->usage & 1) && (d->usage & 2));
    assert(sm < s->mips && dm < d->mips && sl + layers <= s->layers && dl + layers <= d->layers);
    logbook.copy[logbook.copies++] = (CopyRegion){src,dst,sm,sl,dm,dl,w,h,layers};
}
