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
} Resource;

static _Thread_local struct {
    Resource objects[512];
    uint32_t created, released, uploads, passes;
    uint64_t max_buffer;
    Upload upload;
    Pass pass[32];
    Draw draws[32][64], current;
    float vertices[512], uniforms[532];
} logbook;

void record_reset(uint64_t max_buffer) {
    memset(&logbook, 0, sizeof logbook);
    logbook.max_buffer = max_buffer;
}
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
    assert(id < 512);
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
void sgl_retain_view(uint64_t id) { ++live(id, 3)->refs; }
uint64_t sgl_limit(uint64_t device, uint32_t which) { return which ? logbook.max_buffer : 2048; }
uint64_t sgl_buffer(uint64_t device, uint64_t size, uint32_t usage) {
    assert(size <= logbook.max_buffer);
    uint64_t id = create(1);
    logbook.objects[id].size = size;
    logbook.objects[id].usage = usage;
    return id;
}
void sgl_write(uint64_t q, uint64_t id, const uint8_t *bytes, size_t n) {
    assert(n <= live(id, 1)->size);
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
    uint64_t id = create(4);
    Resource *r = live(id, 4);
    r->width = w;
    r->height = h;
    r->format = format;
    return id;
}
uint64_t sgl_view(uint64_t texture, uint32_t base, uint32_t layers) {
    live(texture, 4);
    return create(3);
}
void sgl_write_texture(uint64_t q, uint64_t texture, uint32_t x, uint32_t y, uint32_t layer,
                       uint32_t w, uint32_t h, uint32_t pitch, const uint8_t *data, size_t length) {
    Resource *r = live(texture, 4);
    assert(x + w <= r->width && y + h <= r->height && length >= 4);
    ++logbook.uploads;
    logbook.upload = (Upload){texture, r->width, r->height, r->format, x, y, w, h, pitch, {0}};
    memcpy(logbook.upload.pixel, data, 4);
}
uint64_t sgl_sampler_filter(uint64_t d, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t aniso) { return create(2); }
uint64_t sgl_shader(uint64_t d, const uint8_t *source, size_t n) { return create(5); }
uint64_t sgl_layout(uint64_t d, const uint32_t *words, size_t n) { return create(6); }
uint64_t sgl_group(uint64_t d, uint64_t layout, const uint64_t *words, size_t n) {
    live(layout, 6);
    for (size_t i = 0; i < n; i += 3) live(words[i+2], (uint32_t)words[i+1]);
    return create(7);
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
    assert(logbook.passes < 32 && n > 0 && no == n*2 && nc == n*4);
    Pass *p = &logbook.pass[logbook.passes++];
    p->view = views[0];
    p->targets = (uint32_t)n;
    p->load = ops[0];
    memcpy(p->clear, clears, sizeof p->clear);
    logbook.current = (Draw){0};
    return create(9);
}
void sgl_set_pipeline(uint64_t pass, uint64_t id) {
    Resource *r = live(id, 8);
    logbook.current.blend = r->blend;
    logbook.current.mask = r->mask;
}
void sgl_set_group(uint64_t pass, uint32_t slot, uint64_t group) { live(group, 7); }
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
void sgl_end(uint64_t pass) { sgl_release(9, pass); }
