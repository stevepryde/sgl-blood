// SPDX-License-Identifier: MIT OR Apache-2.0
#include <AudioToolbox/AudioToolbox.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { CAPACITY = 4096, BLOCK = 256, FADE_FRAMES = 32 };
typedef struct Entry {
    uint64_t id;
    struct Entry *next;
    AudioQueueRef queue;
    _Atomic uint64_t read, write;
    float last_l, last_r;
    uint32_t fade_in;
    bool starved;
    float *pcm;
    size_t frames;
} Entry;

// Only control calls enter the table. The queue owns a stable context until
// synchronous disposal returns. No callback takes a lock or calls Blood.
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

void sgl_audio_close(uint64_t id) {
    pthread_mutex_lock(&lock);
    Entry **p = &entries;
    while (*p && (*p)->id != id) p = &(*p)->next;
    Entry *e = *p;
    if (e) *p = e->next;
    pthread_mutex_unlock(&lock);
    if (!e) return;
    if (e->queue) AudioQueueDispose(e->queue, true);
    free(e->pcm);
    free(e);
}

static AudioStreamBasicDescription stereo(double rate) {
    return (AudioStreamBasicDescription){
        .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
        .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8,
        .mChannelsPerFrame = 2, .mBitsPerChannel = 32
    };
}

static void refill(void *context, AudioQueueRef queue, AudioQueueBufferRef buffer) {
    Entry *e = context;
    uint64_t r = atomic_load_explicit(&e->read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&e->write, memory_order_acquire);
    uint64_t n = w - r;
    if (n > BLOCK) n = BLOCK;
    float *out = buffer->mAudioData;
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
    buffer->mAudioDataByteSize = BLOCK*8;
    AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
}

uint64_t sgl_audio_open(uint32_t rate) {
    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    e->pcm = calloc(CAPACITY, 8);
    AudioStreamBasicDescription fmt = stereo(rate);
    if (!e->pcm || !rate || AudioQueueNewOutput(&fmt, refill, e, NULL, NULL, 0, &e->queue)) goto fail;
    for (int i = 0; i < 3; ++i) {
        AudioQueueBufferRef b;
        if (AudioQueueAllocateBuffer(e->queue, BLOCK*8, &b)) goto fail;
        refill(e, e->queue, b);
    }
    if (AudioQueueStart(e->queue, NULL)) goto fail;
    return publish(e);
fail:
    if (e->queue) AudioQueueDispose(e->queue, true);
    free(e->pcm);
    free(e);
    return 0;
}

int64_t sgl_audio_available(uint64_t id) {
    pthread_mutex_lock(&lock);
    Entry *e = lookup(id);
    int64_t n = e && e->queue ? CAPACITY - (int64_t)(atomic_load_explicit(&e->write, memory_order_relaxed) -
                                                     atomic_load_explicit(&e->read, memory_order_acquire))
                              : -1;
    pthread_mutex_unlock(&lock);
    return n;
}

bool sgl_audio_push_frames(uint64_t id, const float *pcm, size_t count) {
    pthread_mutex_lock(&lock);
    Entry *e = lookup(id);
    bool ok = e && e->queue && count % 2 == 0;
    if (ok) {
        uint64_t w = atomic_load_explicit(&e->write, memory_order_relaxed);
        uint64_t r = atomic_load_explicit(&e->read, memory_order_acquire);
        ok = count/2 <= CAPACITY - (w - r);
        if (ok) {
            for (size_t i = 0; i < count/2; ++i)
                memcpy(e->pcm + 2*((w+i) % CAPACITY), pcm + 2*i, 8);
            atomic_store_explicit(&e->write, w + count/2, memory_order_release);
        }
    }
    pthread_mutex_unlock(&lock);
    return ok;
}

typedef struct { const uint8_t *bytes; size_t len; } Source;
static SInt64 size_of_source(void *ctx) { return ((Source *)ctx)->len; }
static OSStatus read_source(void *ctx, SInt64 pos, UInt32 size, void *out, UInt32 *got) {
    Source *s = ctx;
    *got = 0;
    if (pos < 0 || (uint64_t)pos >= s->len) return noErr;
    if (size > s->len-pos) size = (UInt32)(s->len-pos);
    memcpy(out, s->bytes + pos, size);
    *got = size;
    return noErr;
}

static uint16_t rd16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

// Validate every source channel of an IEEE float WAV before AudioToolbox
// downmixes multichannel inputs to stereo.
static bool valid_wav_floats(const uint8_t *bytes, size_t len) {
    if (len < 44 || memcmp(bytes, "RIFF", 4) || memcmp(bytes + 8, "WAVE", 4)) return true;
    uint16_t fmt = 0, bps = 0;
    const uint8_t *data = NULL;
    size_t data_len = 0;
    for (size_t pos = 12; pos + 8 <= len;) {
        uint32_t sz = rd32(bytes + pos + 4);
        if (sz > len - (pos + 8)) break;
        if (!memcmp(bytes + pos, "fmt ", 4) && sz >= 16) {
            fmt = rd16(bytes + pos + 8);
            bps = rd16(bytes + pos + 22);
        } else if (!memcmp(bytes + pos, "data", 4)) {
            data = bytes + pos + 8;
            data_len = sz;
        }
        pos += 8 + (size_t)sz + (sz & 1u);
    }
    if (!data || fmt != 3 || bps != 32) return true;
    for (size_t i = 0; i < data_len / 4; ++i) {
        float sample;
        memcpy(&sample, data + 4 * i, 4);
        if (!isfinite(sample) || fabsf(sample) > 1.0f) return false;
    }
    return true;
}

// Decode synchronously while the borrowed input is live. Grow by actual
// frames read, never by a file-supplied duration or packet count.
typedef struct { uint64_t frames; uint32_t rate; } Info;
uint64_t sgl_audio_decode(const uint8_t *bytes, size_t len, Info *info) {
    if (!len || !valid_wav_floats(bytes, len)) return 0;
    Source src = {bytes, len};
    AudioFileID file = NULL;
    ExtAudioFileRef decoder = NULL;
    AudioStreamBasicDescription fmt;
    UInt32 size = sizeof(fmt);
    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    if (AudioFileOpenWithCallbacks(&src, read_source, NULL, size_of_source, NULL, 0, &file)
        || ExtAudioFileWrapAudioFileID(file, false, &decoder)
        || ExtAudioFileGetProperty(decoder, kExtAudioFileProperty_FileDataFormat, &size, &fmt)
        || !(fmt.mSampleRate >= 1 && fmt.mSampleRate <= UINT32_MAX)) goto fail;
    fmt = stereo(fmt.mSampleRate);
    if (ExtAudioFileSetProperty(decoder, kExtAudioFileProperty_ClientDataFormat, size, &fmt)) goto fail;
    // Lossy formats can overshoot full scale even when their input was normalized.
    bool wav = len >= 12 && !memcmp(bytes, "RIFF", 4) && !memcmp(bytes + 8, "WAVE", 4);
    size_t capacity = 0;
    for (;;) {
        UInt32 n = 4096;
        if (capacity - e->frames < n) {
            if (capacity > SIZE_MAX/16) goto fail;
            capacity = capacity ? capacity*2 : n;
            float *pcm = realloc(e->pcm, capacity*8);
            if (!pcm) goto fail;
            e->pcm = pcm;
        }
        float *samples = e->pcm + 2*e->frames;
        AudioBufferList list = {1, {{2, n*8, samples}}};
        if (ExtAudioFileRead(decoder, &n, &list)) goto fail;
        if (!n) break;
        for (UInt32 i = 0; i < 2*n; ++i) {
            if (!isfinite(samples[i]) || (wav && fabsf(samples[i]) > 1.0f)) goto fail;
        }
        e->frames += n;
    }
    if (!e->frames) goto fail;
    ExtAudioFileDispose(decoder);
    AudioFileClose(file);
    *info = (Info){e->frames, (uint32_t)fmt.mSampleRate};
    return publish(e);
fail:
    if (decoder) ExtAudioFileDispose(decoder);
    if (file) AudioFileClose(file);
    free(e->pcm);
    free(e);
    return 0;
}

bool sgl_audio_copy_pcm(uint64_t id, float *out, size_t count) {
    pthread_mutex_lock(&lock);
    Entry *e = lookup(id);
    bool ok = e && !e->queue && count == e->frames*2;
    if (ok) memcpy(out, e->pcm, count*sizeof(float));
    pthread_mutex_unlock(&lock);
    return ok;
}
