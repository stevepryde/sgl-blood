// SPDX-License-Identifier: MIT OR Apache-2.0
#include <AudioToolbox/AudioToolbox.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { CAPACITY = 2048, BLOCK = 256 };
typedef struct Entry {
    uint64_t id;
    struct Entry *next;
    AudioQueueRef queue;
    _Atomic uint64_t read, write;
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
    uint64_t r = atomic_load(&e->read);
    uint64_t n = atomic_load(&e->write) - r;
    if (n > BLOCK) n = BLOCK;
    float *out = buffer->mAudioData;
    for (size_t i = 0; i < n; ++i)
        memcpy(out + 2*i, e->pcm + 2*((r+i) % CAPACITY), 8);
    atomic_store(&e->read, r+n);
    memset(out + 2*n, 0, (BLOCK-n)*8);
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
    int64_t n = e && e->queue ? CAPACITY - (int64_t)(atomic_load(&e->write) - atomic_load(&e->read)) : -1;
    pthread_mutex_unlock(&lock);
    return n;
}

bool sgl_audio_push_frames(uint64_t id, const float *pcm, size_t count) {
    pthread_mutex_lock(&lock);
    Entry *e = lookup(id);
    bool ok = e && e->queue && count % 2 == 0;
    if (ok) {
        uint64_t w = atomic_load(&e->write);
        ok = count/2 <= CAPACITY - (w - atomic_load(&e->read));
        if (ok) {
            for (size_t i = 0; i < count/2; ++i)
                memcpy(e->pcm + 2*((w+i) % CAPACITY), pcm + 2*i, 8);
            atomic_store(&e->write, w + count/2);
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

// Decode synchronously while the borrowed input is live. Grow by actual
// frames read, never by a file-supplied duration or packet count.
typedef struct { uint64_t frames; uint32_t rate; } Info;
uint64_t sgl_audio_decode(const uint8_t *bytes, size_t len, Info *info) {
    Source src = {bytes, len};
    AudioFileID file = NULL;
    ExtAudioFileRef decoder = NULL;
    AudioStreamBasicDescription fmt;
    UInt32 size = sizeof(fmt);
    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    if (!len || AudioFileOpenWithCallbacks(&src, read_source, NULL, size_of_source, NULL, 0, &file)
        || ExtAudioFileWrapAudioFileID(file, false, &decoder)
        || ExtAudioFileGetProperty(decoder, kExtAudioFileProperty_FileDataFormat, &size, &fmt)
        || !(fmt.mSampleRate >= 1 && fmt.mSampleRate <= UINT32_MAX)) goto fail;
    fmt = stereo(fmt.mSampleRate);
    if (ExtAudioFileSetProperty(decoder, kExtAudioFileProperty_ClientDataFormat, size, &fmt)) goto fail;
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
        AudioBufferList list = {1, {{2, n*8, e->pcm + 2*e->frames}}};
        if (ExtAudioFileRead(decoder, &n, &list)) goto fail;
        if (!n) break;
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
