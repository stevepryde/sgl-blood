// SPDX-License-Identifier: MIT OR Apache-2.0
// Linux native audio backend: PulseAudio/PipeWire (libpulse-simple) with ALSA (libasound) fallback.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { CAPACITY = 4096, BLOCK = 256, FADE_FRAMES = 32 };

// Minimal PulseAudio simple API ABI (stable since PulseAudio 0.9 / PipeWire-pulse).
typedef enum { PA_STREAM_PLAYBACK = 1 } PaStreamDir;
typedef enum { PA_SAMPLE_FLOAT32LE = 5 } PaSampleFormat;
typedef struct {
    PaSampleFormat format;
    uint32_t rate;
    uint8_t channels;
} PaSampleSpec;
typedef struct {
    uint32_t maxlength;
    uint32_t tlength;
    uint32_t prebuf;
    uint32_t minreq;
    uint32_t fragsize;
} PaBufferAttr;

typedef struct {
    void *lib;
    void *(*simple_new)(const char *, const char *, PaStreamDir, const char *,
                        const char *, const PaSampleSpec *, const void *,
                        const PaBufferAttr *, int *);
    int (*simple_write)(void *, const void *, size_t, int *);
    void (*simple_free)(void *);
} PulseApi;

// Minimal ALSA PCM API ABI (libasound.so.2).
typedef struct {
    void *lib;
    int (*pcm_open)(void **, const char *, int, int);
    int (*pcm_set_params)(void *, int, int, unsigned int, unsigned int, int, unsigned int);
    long (*pcm_writei)(void *, const void *, unsigned long);
    int (*pcm_recover)(void *, int, int);
    int (*pcm_close)(void *);
} AlsaApi;

// Minimal libsndfile API ABI (optional codec decode).
enum {
    SF_FORMAT_WAV = 0x010000, SF_FORMAT_WAVEX = 0x130000, SF_FORMAT_TYPEMASK = 0x0FFF0000,
    SF_FORMAT_FLOAT = 0x0006, SF_FORMAT_DOUBLE = 0x0007, SF_FORMAT_SUBMASK = 0x0000FFFF
};
typedef struct {
    int64_t frames;
    int samplerate;
    int channels;
    int format;
    int sections;
    int seekable;
} SfInfo;
typedef struct {
    int64_t (*get_filelen)(void *);
    int64_t (*seek)(int64_t, int, void *);
    int64_t (*read)(void *, int64_t, void *);
    int64_t (*write)(const void *, int64_t, void *);
    int64_t (*tell)(void *);
} SfVirtualIo;
typedef struct {
    void *lib;
    void *(*open_virtual)(SfVirtualIo *, int, SfInfo *, void *);
    int64_t (*readf_float)(void *, float *, int64_t);
    int (*close)(void *);
} SndfileApi;

static PulseApi g_pa;
static AlsaApi g_alsa;
static SndfileApi g_sf;

static bool load_pulse(void) {
    if (g_pa.lib) return true;
    void *lib = dlopen("libpulse-simple.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) lib = dlopen("libpulse-simple.so", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) return false;
    *(void **)(&g_pa.simple_new) = dlsym(lib, "pa_simple_new");
    *(void **)(&g_pa.simple_write) = dlsym(lib, "pa_simple_write");
    *(void **)(&g_pa.simple_free) = dlsym(lib, "pa_simple_free");
    if (!g_pa.simple_new || !g_pa.simple_write || !g_pa.simple_free) {
        dlclose(lib);
        memset(&g_pa, 0, sizeof(g_pa));
        return false;
    }
    g_pa.lib = lib;
    return true;
}

static bool load_alsa(void) {
    if (g_alsa.lib) return true;
    void *lib = dlopen("libasound.so.2", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) lib = dlopen("libasound.so", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) return false;
    *(void **)(&g_alsa.pcm_open) = dlsym(lib, "snd_pcm_open");
    *(void **)(&g_alsa.pcm_set_params) = dlsym(lib, "snd_pcm_set_params");
    *(void **)(&g_alsa.pcm_writei) = dlsym(lib, "snd_pcm_writei");
    *(void **)(&g_alsa.pcm_recover) = dlsym(lib, "snd_pcm_recover");
    *(void **)(&g_alsa.pcm_close) = dlsym(lib, "snd_pcm_close");
    if (!g_alsa.pcm_open || !g_alsa.pcm_set_params || !g_alsa.pcm_writei ||
        !g_alsa.pcm_recover || !g_alsa.pcm_close) {
        dlclose(lib);
        memset(&g_alsa, 0, sizeof(g_alsa));
        return false;
    }
    g_alsa.lib = lib;
    return true;
}

static bool load_sndfile(void) {
    if (g_sf.lib) return true;
    void *lib = dlopen("libsndfile.so.1", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) lib = dlopen("libsndfile.so", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) return false;
    *(void **)(&g_sf.open_virtual) = dlsym(lib, "sf_open_virtual");
    *(void **)(&g_sf.readf_float) = dlsym(lib, "sf_readf_float");
    *(void **)(&g_sf.close) = dlsym(lib, "sf_close");
    if (!g_sf.open_virtual || !g_sf.readf_float || !g_sf.close) {
        dlclose(lib);
        memset(&g_sf, 0, sizeof(g_sf));
        return false;
    }
    g_sf.lib = lib;
    return true;
}

typedef enum { BACKEND_NONE = 0, BACKEND_PULSE = 1, BACKEND_ALSA = 2 } BackendKind;

typedef struct Entry {
    uint64_t id;
    struct Entry *next;
    BackendKind backend;
    void *device;
    pthread_t thread;
    bool thread_started;
    _Atomic bool stop;
    _Atomic uint64_t read, write;
    float last_l, last_r;
    uint32_t fade_in;
    bool starved;
    float *pcm;
    size_t frames;
} Entry;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static Entry *entries;
static uint64_t serial;

static uint64_t publish(Entry *e) {
    pthread_mutex_lock(&lock);
    uint64_t id = e->id = ++serial;
    e->next = entries;
    entries = e;
    pthread_mutex_unlock(&lock);
    return id;
}

static Entry *lookup(uint64_t id) {
    for (Entry *e = entries; e; e = e->next)
        if (e->id == id) return e;
    return NULL;
}

static void fill_block(Entry *e, float *out) {
    uint64_t r = atomic_load_explicit(&e->read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&e->write, memory_order_acquire);
    uint64_t n = w - r;
    if (n > BLOCK) n = BLOCK;
    if (n > 0) {
        if (e->starved) {
            e->starved = false;
            e->fade_in = FADE_FRAMES;
        }
        for (size_t i = 0; i < n; ++i) {
            float l = e->pcm[2 * ((r + i) % CAPACITY)];
            float ri = e->pcm[2 * ((r + i) % CAPACITY) + 1];
            if (e->fade_in > 0) {
                float g = (float)(FADE_FRAMES - e->fade_in + 1) / (float)FADE_FRAMES;
                l *= g;
                ri *= g;
                e->fade_in--;
            }
            out[2 * i] = l;
            out[2 * i + 1] = ri;
        }
        e->last_l = out[2 * (n - 1)];
        e->last_r = out[2 * (n - 1) + 1];
        atomic_store_explicit(&e->read, r + n, memory_order_release);
    }
    if (n < BLOCK) {
        e->starved = true;
        float l = e->last_l, ri = e->last_r;
        for (size_t i = n; i < BLOCK; ++i) {
            l *= 0.85f;
            ri *= 0.85f;
            if (l > -1e-6f && l < 1e-6f) l = 0.0f;
            if (ri > -1e-6f && ri < 1e-6f) ri = 0.0f;
            out[2 * i] = l;
            out[2 * i + 1] = ri;
        }
        e->last_l = l;
        e->last_r = ri;
    }
}

static void *audio_thread(void *arg) {
    Entry *e = arg;
    float block[BLOCK * 2];
    while (!atomic_load_explicit(&e->stop, memory_order_acquire)) {
        fill_block(e, block);
        if (e->backend == BACKEND_PULSE) {
            int err = 0;
            if (g_pa.simple_write(e->device, block, sizeof(block), &err) < 0) break;
        } else if (e->backend == BACKEND_ALSA) {
            long wr = g_alsa.pcm_writei(e->device, block, BLOCK);
            if (wr < 0) {
                if (g_alsa.pcm_recover(e->device, (int)wr, 1) < 0) break;
            }
        }
    }
    return NULL;
}

void sgl_audio_close(uint64_t id) {
    pthread_mutex_lock(&lock);
    Entry **p = &entries;
    while (*p && (*p)->id != id) p = &(*p)->next;
    Entry *e = *p;
    if (e) *p = e->next;
    pthread_mutex_unlock(&lock);
    if (!e) return;
    atomic_store_explicit(&e->stop, true, memory_order_release);
    if (e->thread_started) pthread_join(e->thread, NULL);
    if (e->device) {
        if (e->backend == BACKEND_PULSE) g_pa.simple_free(e->device);
        else if (e->backend == BACKEND_ALSA) g_alsa.pcm_close(e->device);
    }
    free(e->pcm);
    free(e);
}

uint64_t sgl_audio_open(uint32_t rate) {
    if (!rate) return 0;
    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    e->pcm = calloc(CAPACITY, 8);
    if (!e->pcm) goto fail;

    if (load_pulse()) {
        PaSampleSpec ss = {.format = PA_SAMPLE_FLOAT32LE, .rate = rate, .channels = 2};
        PaBufferAttr attr = {
            .maxlength = (uint32_t)-1,
            .tlength = BLOCK * 8 * 4,
            .prebuf = (uint32_t)-1,
            .minreq = BLOCK * 8,
            .fragsize = (uint32_t)-1,
        };
        int err = 0;
        e->device = g_pa.simple_new(NULL, "sgl", PA_STREAM_PLAYBACK, NULL, "audio", &ss, NULL, &attr, &err);
        if (e->device) e->backend = BACKEND_PULSE;
    }
    if (!e->device && load_alsa()) {
        // SND_PCM_STREAM_PLAYBACK = 0, SND_PCM_FORMAT_FLOAT_LE = 14, SND_PCM_ACCESS_RW_INTERLEAVED = 3
        if (g_alsa.pcm_open(&e->device, "default", 0, 0) == 0) {
            if (g_alsa.pcm_set_params(e->device, 14, 3, 2, rate, 1, 40000) == 0) {
                e->backend = BACKEND_ALSA;
            } else {
                g_alsa.pcm_close(e->device);
                e->device = NULL;
            }
        }
    }
    if (!e->device) goto fail;

    if (pthread_create(&e->thread, NULL, audio_thread, e) != 0) goto fail;
    e->thread_started = true;
    return publish(e);

fail:
    if (e->device) {
        if (e->backend == BACKEND_PULSE) g_pa.simple_free(e->device);
        else if (e->backend == BACKEND_ALSA) g_alsa.pcm_close(e->device);
    }
    free(e->pcm);
    free(e);
    return 0;
}

int64_t sgl_audio_available(uint64_t id) {
    pthread_mutex_lock(&lock);
    Entry *e = lookup(id);
    int64_t n = e && e->device
        ? CAPACITY - (int64_t)(atomic_load_explicit(&e->write, memory_order_relaxed) -
                               atomic_load_explicit(&e->read, memory_order_acquire))
        : -1;
    pthread_mutex_unlock(&lock);
    return n;
}

bool sgl_audio_push_frames(uint64_t id, const float *pcm, size_t count) {
    pthread_mutex_lock(&lock);
    Entry *e = lookup(id);
    bool ok = e && e->device && (count % 2 == 0);
    if (ok) {
        uint64_t w = atomic_load_explicit(&e->write, memory_order_relaxed);
        uint64_t r = atomic_load_explicit(&e->read, memory_order_acquire);
        ok = count / 2 <= CAPACITY - (w - r);
        if (ok) {
            for (size_t i = 0; i < count / 2; ++i)
                memcpy(e->pcm + 2 * ((w + i) % CAPACITY), pcm + 2 * i, 8);
            atomic_store_explicit(&e->write, w + count / 2, memory_order_release);
        }
    }
    pthread_mutex_unlock(&lock);
    return ok;
}

typedef struct { uint64_t frames; uint32_t rate; } Info;

static uint16_t rd16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

typedef enum { WAV_FALLBACK, WAV_INVALID, WAV_DECODED } WavResult;

static WavResult decode_wav(const uint8_t *bytes, size_t len, float **out_pcm, size_t *out_frames, uint32_t *out_rate) {
    if (len < 44 || memcmp(bytes, "RIFF", 4) || memcmp(bytes + 8, "WAVE", 4)) return WAV_FALLBACK;
    uint16_t fmt = 0, ch = 0, bps = 0;
    uint32_t rate = 0;
    const uint8_t *data = NULL;
    size_t data_len = 0;
    for (size_t pos = 12; pos + 8 <= len;) {
        uint32_t sz = rd32(bytes + pos + 4);
        if (sz > len - (pos + 8)) break;
        if (!memcmp(bytes + pos, "fmt ", 4) && sz >= 16) {
            fmt = rd16(bytes + pos + 8);
            ch = rd16(bytes + pos + 10);
            rate = rd32(bytes + pos + 12);
            bps = rd16(bytes + pos + 22);
        } else if (!memcmp(bytes + pos, "data", 4)) {
            data = bytes + pos + 8;
            data_len = sz;
        }
        pos += 8 + (size_t)sz + (sz & 1u);
    }
    // Validate every source channel before multichannel WAVs reach libsndfile.
    if (data && fmt == 3 && bps == 32) {
        for (size_t i = 0; i < data_len / 4; ++i) {
            float sample;
            memcpy(&sample, data + 4*i, 4);
            if (!isfinite(sample) || fabsf(sample) > 1.0f) return WAV_INVALID;
        }
    }
    if (!data || !rate || (ch != 1 && ch != 2)) return WAV_FALLBACK;
    size_t bytes_per_sample = bps / 8u;
    if ((fmt == 1 && (bps == 16 || bps == 24)) || (fmt == 3 && bps == 32)) {
        size_t stride = ch * bytes_per_sample;
        size_t frames = data_len / stride;
        if (!frames || frames > SIZE_MAX / 8) return WAV_FALLBACK;
        float *pcm = malloc(frames * 8);
        if (!pcm) return WAV_FALLBACK;
        for (size_t i = 0; i < frames; ++i) {
            float s[2] = {0.0f, 0.0f};
            for (uint16_t c = 0; c < ch; ++c) {
                const uint8_t *p = data + i * stride + c * bytes_per_sample;
                if (fmt == 1 && bps == 16) {
                    s[c] = (float)(int16_t)rd16(p) / 32768.0f;
                } else if (fmt == 1 && bps == 24) {
                    int32_t v = (int32_t)p[0] | ((int32_t)p[1] << 8) | ((int32_t)(int8_t)p[2] << 16);
                    s[c] = (float)v / 8388608.0f;
                } else {
                    memcpy(&s[c], p, 4);
                }
            }
            pcm[2 * i] = s[0];
            pcm[2 * i + 1] = (ch == 2) ? s[1] : s[0];
        }
        *out_pcm = pcm;
        *out_frames = frames;
        *out_rate = rate;
        return WAV_DECODED;
    }
    return WAV_FALLBACK;
}

typedef struct { const uint8_t *bytes; size_t len, pos; } MemSrc;
static int64_t sf_len(void *u) { return (int64_t)((MemSrc *)u)->len; }
static int64_t sf_tell(void *u) { return (int64_t)((MemSrc *)u)->pos; }
static int64_t sf_seek(int64_t off, int whence, void *u) {
    MemSrc *m = u;
    int64_t base = whence == 0 ? 0 : (whence == 1 ? (int64_t)m->pos : (int64_t)m->len);
    int64_t next = base + off;
    if (next < 0 || (uint64_t)next > m->len) return -1;
    m->pos = (size_t)next;
    return next;
}
static int64_t sf_read(void *ptr, int64_t count, void *u) {
    MemSrc *m = u;
    if (count <= 0 || m->pos >= m->len) return 0;
    size_t avail = m->len - m->pos;
    size_t n = (size_t)count < avail ? (size_t)count : avail;
    memcpy(ptr, m->bytes + m->pos, n);
    m->pos += n;
    return (int64_t)n;
}
static int64_t sf_write(const void *ptr, int64_t count, void *u) { (void)ptr; (void)count; (void)u; return 0; }

uint64_t sgl_audio_decode(const uint8_t *bytes, size_t len, Info *info) {
    if (!bytes || !len || !info) return 0;
    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    uint32_t rate = 0;
    WavResult result = decode_wav(bytes, len, &e->pcm, &e->frames, &rate);
    if (result == WAV_INVALID) goto fail;
    if (result == WAV_DECODED) {
        *info = (Info){e->frames, rate};
        return publish(e);
    }
    if (load_sndfile()) {
        MemSrc src = {bytes, len, 0};
        SfVirtualIo vio = {sf_len, sf_seek, sf_read, sf_write, sf_tell};
        SfInfo sfi = {0};
        void *sf = g_sf.open_virtual(&vio, 0x10 /* SFM_READ */, &sfi, &src);
        if (sf && sfi.samplerate > 0 && sfi.channels > 0 && sfi.channels <= 8) {
            int type = sfi.format & SF_FORMAT_TYPEMASK;
            int subtype = sfi.format & SF_FORMAT_SUBMASK;
            bool normalized = type == SF_FORMAT_WAV || type == SF_FORMAT_WAVEX ||
                              subtype == SF_FORMAT_FLOAT || subtype == SF_FORMAT_DOUBLE;
            float scratch[4096 * 8];
            size_t cap = 0;
            for (;;) {
                int64_t got = g_sf.readf_float(sf, scratch, 4096);
                if (got <= 0) break;
                for (int64_t i = 0; i < got * sfi.channels; ++i) {
                    if (!isfinite(scratch[i]) || (normalized && fabsf(scratch[i]) > 1.0f)) {
                        g_sf.close(sf);
                        goto fail;
                    }
                }
                if (cap - e->frames < (size_t)got) {
                    size_t ncap = cap ? cap * 2 : 4096;
                    while (ncap < e->frames + (size_t)got) ncap *= 2;
                    float *np = realloc(e->pcm, ncap * 8);
                    if (!np) { g_sf.close(sf); goto fail; }
                    e->pcm = np;
                    cap = ncap;
                }
                for (int64_t i = 0; i < got; ++i) {
                    float l = scratch[i * sfi.channels];
                    float r = sfi.channels >= 2 ? scratch[i * sfi.channels + 1] : l;
                    e->pcm[2 * (e->frames + (size_t)i)] = l;
                    e->pcm[2 * (e->frames + (size_t)i) + 1] = r;
                }
                e->frames += (size_t)got;
            }
            g_sf.close(sf);
            if (e->frames) {
                *info = (Info){e->frames, (uint32_t)sfi.samplerate};
                return publish(e);
            }
        } else if (sf) {
            g_sf.close(sf);
        }
    }
fail:
    free(e->pcm);
    free(e);
    return 0;
}

bool sgl_audio_copy_pcm(uint64_t id, float *out, size_t count) {
    pthread_mutex_lock(&lock);
    Entry *e = lookup(id);
    bool ok = e && !e->device && count == e->frames * 2;
    if (ok) memcpy(out, e->pcm, count * sizeof(float));
    pthread_mutex_unlock(&lock);
    return ok;
}
