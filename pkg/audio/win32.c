// SPDX-License-Identifier: MIT OR Apache-2.0
// Windows native audio backend: WASAPI shared-mode stereo float32 playback + WAV decoder.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <mmreg.h>
#include <ksmedia.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { CAPACITY = 4096, BLOCK = 256, FADE_FRAMES = 32 };

#ifndef AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
#define AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM 0x80000000u
#endif
#ifndef AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY
#define AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY 0x08000000u
#endif

static const CLSID CLSID_SGL_MMDeviceEnumerator = {
    0xbcde0395, 0xe52f, 0x467c, {0x8e, 0x3d, 0xc4, 0x57, 0x92, 0x91, 0x69, 0x2e}};
static const IID IID_SGL_IMMDeviceEnumerator = {
    0xa95664d2, 0x9614, 0x4f35, {0xa7, 0x46, 0xde, 0x8d, 0xb6, 0x36, 0x17, 0xe6}};
static const IID IID_SGL_IAudioClient = {
    0x1cb9ad4c, 0xdbfa, 0x4c32, {0xb1, 0x78, 0xc2, 0xf5, 0x68, 0xa7, 0x03, 0xb2}};
static const IID IID_SGL_IAudioRenderClient = {
    0xf294acfc, 0x3146, 0x4483, {0xa7, 0xbf, 0xad, 0xdc, 0xa7, 0xc2, 0x60, 0xe2}};
static const GUID SUBTYPE_SGL_IEEE_FLOAT = {
    0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

typedef struct Entry {
    uint64_t id;
    struct Entry *next;
    uint32_t rate;
    HANDLE thread;
    HANDLE ready_event;
    bool open_ok;
    _Atomic bool stop;
    _Atomic uint64_t read, write;
    float last_l, last_r;
    uint32_t fade_in;
    bool starved;
    float *pcm;
    size_t frames;
} Entry;

static SRWLOCK lock = SRWLOCK_INIT;
static Entry *entries;
static uint64_t serial;

static uint64_t publish(Entry *e) {
    AcquireSRWLockExclusive(&lock);
    uint64_t id = e->id = ++serial;
    e->next = entries;
    entries = e;
    ReleaseSRWLockExclusive(&lock);
    return id;
}

static Entry *lookup(uint64_t id) {
    for (Entry *e = entries; e; e = e->next)
        if (e->id == id) return e;
    return NULL;
}

static void fill_frames(Entry *e, float *out, UINT32 want) {
    uint64_t r = atomic_load_explicit(&e->read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&e->write, memory_order_acquire);
    uint64_t n = w - r;
    if (n > want) n = want;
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
    if (n < want) {
        e->starved = true;
        float l = e->last_l, ri = e->last_r;
        for (size_t i = n; i < want; ++i) {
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

static DWORD WINAPI wasapi_thread(LPVOID param) {
    Entry *e = (Entry *)param;
    HRESULT hr = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    bool com_init = SUCCEEDED(hr);
    IMMDeviceEnumerator *enumerator = NULL;
    IMMDevice *device = NULL;
    IAudioClient *client = NULL;
    IAudioRenderClient *render = NULL;
    HANDLE wake = NULL;
    UINT32 buf_frames = 0;

    if (FAILED(CoCreateInstance(&CLSID_SGL_MMDeviceEnumerator, NULL, CLSCTX_ALL,
                                &IID_SGL_IMMDeviceEnumerator, (void **)&enumerator)))
        goto done;
    if (FAILED(IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, eRender, eConsole, &device)))
        goto done;
    if (FAILED(IMMDevice_Activate(device, &IID_SGL_IAudioClient, CLSCTX_ALL, NULL, (void **)&client)))
        goto done;

    WAVEFORMATEXTENSIBLE fmt;
    memset(&fmt, 0, sizeof(fmt));
    fmt.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
    fmt.Format.nChannels = 2;
    fmt.Format.nSamplesPerSec = e->rate;
    fmt.Format.wBitsPerSample = 32;
    fmt.Format.nBlockAlign = 8;
    fmt.Format.nAvgBytesPerSec = e->rate * 8;
    fmt.Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
    fmt.Samples.wValidBitsPerSample = 32;
    fmt.dwChannelMask = SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT;
    fmt.SubFormat = SUBTYPE_SGL_IEEE_FLOAT;

    DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                  AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    REFERENCE_TIME duration = 400000; // 40ms
    if (FAILED(IAudioClient_Initialize(client, AUDCLNT_SHAREMODE_SHARED, flags, duration, 0,
                                       &fmt.Format, NULL)))
        goto done;
    if (FAILED(IAudioClient_GetBufferSize(client, &buf_frames)) || !buf_frames) goto done;
    wake = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!wake || FAILED(IAudioClient_SetEventHandle(client, wake))) goto done;
    if (FAILED(IAudioClient_GetService(client, &IID_SGL_IAudioRenderClient, (void **)&render)))
        goto done;

    BYTE *data = NULL;
    if (SUCCEEDED(IAudioRenderClient_GetBuffer(render, buf_frames, &data))) {
        memset(data, 0, (size_t)buf_frames * 8);
        IAudioRenderClient_ReleaseBuffer(render, buf_frames, 0);
    }
    if (FAILED(IAudioClient_Start(client))) goto done;

    e->open_ok = true;
    SetEvent(e->ready_event);

    while (!atomic_load_explicit(&e->stop, memory_order_acquire)) {
        WaitForSingleObject(wake, 20);
        if (atomic_load_explicit(&e->stop, memory_order_acquire)) break;
        UINT32 padding = 0;
        if (FAILED(IAudioClient_GetCurrentPadding(client, &padding))) break;
        UINT32 avail = buf_frames > padding ? buf_frames - padding : 0;
        if (!avail) continue;
        BYTE *buf = NULL;
        if (FAILED(IAudioRenderClient_GetBuffer(render, avail, &buf))) break;
        fill_frames(e, (float *)buf, avail);
        IAudioRenderClient_ReleaseBuffer(render, avail, 0);
    }
    IAudioClient_Stop(client);

done:
    if (!e->open_ok) SetEvent(e->ready_event);
    if (wake) CloseHandle(wake);
    if (render) IAudioRenderClient_Release(render);
    if (client) IAudioClient_Release(client);
    if (device) IMMDevice_Release(device);
    if (enumerator) IMMDeviceEnumerator_Release(enumerator);
    if (com_init) CoUninitialize();
    return 0;
}

void sgl_audio_close(uint64_t id) {
    AcquireSRWLockExclusive(&lock);
    Entry **p = &entries;
    while (*p && (*p)->id != id) p = &(*p)->next;
    Entry *e = *p;
    if (e) *p = e->next;
    ReleaseSRWLockExclusive(&lock);
    if (!e) return;
    atomic_store_explicit(&e->stop, true, memory_order_release);
    if (e->thread) {
        WaitForSingleObject(e->thread, INFINITE);
        CloseHandle(e->thread);
    }
    if (e->ready_event) CloseHandle(e->ready_event);
    free(e->pcm);
    free(e);
}

uint64_t sgl_audio_open(uint32_t rate) {
    if (!rate) return 0;
    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    e->rate = rate;
    e->pcm = calloc(CAPACITY, 8);
    e->ready_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!e->pcm || !e->ready_event) goto fail;
    e->thread = CreateThread(NULL, 0, wasapi_thread, e, 0, NULL);
    if (!e->thread) goto fail;
    WaitForSingleObject(e->ready_event, INFINITE);
    if (!e->open_ok) {
        WaitForSingleObject(e->thread, INFINITE);
        goto fail;
    }
    return publish(e);
fail:
    if (e->thread) CloseHandle(e->thread);
    if (e->ready_event) CloseHandle(e->ready_event);
    free(e->pcm);
    free(e);
    return 0;
}

int64_t sgl_audio_available(uint64_t id) {
    AcquireSRWLockShared(&lock);
    Entry *e = lookup(id);
    int64_t n = e && e->thread
        ? CAPACITY - (int64_t)(atomic_load_explicit(&e->write, memory_order_relaxed) -
                               atomic_load_explicit(&e->read, memory_order_acquire))
        : -1;
    ReleaseSRWLockShared(&lock);
    return n;
}

bool sgl_audio_push_frames(uint64_t id, const float *pcm, size_t count) {
    AcquireSRWLockShared(&lock);
    Entry *e = lookup(id);
    bool ok = e && e->thread && (count % 2 == 0);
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
    ReleaseSRWLockShared(&lock);
    return ok;
}

typedef struct { uint64_t frames; uint32_t rate; } Info;
static uint16_t rd16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

uint64_t sgl_audio_decode(const uint8_t *bytes, size_t len, Info *info) {
    if (!bytes || len < 44 || !info || memcmp(bytes, "RIFF", 4) || memcmp(bytes + 8, "WAVE", 4))
        return 0;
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
    if (!data || !rate || (ch != 1 && ch != 2)) return 0;
    size_t bps_bytes = bps / 8u;
    if (!((fmt == 1 && (bps == 16 || bps == 24)) || (fmt == 3 && bps == 32))) return 0;
    size_t stride = ch * bps_bytes;
    size_t frames = data_len / stride;
    if (!frames || frames > SIZE_MAX / 8) return 0;

    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    e->pcm = malloc(frames * 8);
    if (!e->pcm) { free(e); return 0; }
    for (size_t i = 0; i < frames; ++i) {
        float s[2] = {0.0f, 0.0f};
        for (uint16_t c = 0; c < ch; ++c) {
            const uint8_t *p = data + i * stride + c * bps_bytes;
            if (fmt == 1 && bps == 16) s[c] = (float)(int16_t)rd16(p) / 32768.0f;
            else if (fmt == 1 && bps == 24) {
                int32_t v = (int32_t)p[0] | ((int32_t)p[1] << 8) | ((int32_t)(int8_t)p[2] << 16);
                s[c] = (float)v / 8388608.0f;
            } else {
                memcpy(&s[c], p, 4);
                if (!isfinite(s[c]) || fabsf(s[c]) > 1.0f) {
                    free(e->pcm);
                    free(e);
                    return 0;
                }
            }
        }
        e->pcm[2 * i] = s[0];
        e->pcm[2 * i + 1] = (ch == 2) ? s[1] : s[0];
    }
    e->frames = frames;
    *info = (Info){frames, rate};
    return publish(e);
}

bool sgl_audio_copy_pcm(uint64_t id, float *out, size_t count) {
    AcquireSRWLockShared(&lock);
    Entry *e = lookup(id);
    bool ok = e && !e->thread && count == e->frames * 2;
    if (ok) memcpy(out, e->pcm, count * sizeof(float));
    ReleaseSRWLockShared(&lock);
    return ok;
}
