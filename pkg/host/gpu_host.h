// SPDX-License-Identifier: MIT OR Apache-2.0
// Reusable native WebGPU (wgpu-native) + pull-based window host for Blood apps.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdatomic.h>
#include <webgpu/wgpu.h>

#define SGL_HOST_HANDLE(ptr) ((uint64_t)(uintptr_t)(ptr))

enum {
    SGL_HOST_TIMING_SLOTS = 4,
    SGL_HOST_EVENT_KEY = 1,
    SGL_HOST_EVENT_TEXT = 2,
    SGL_HOST_EVENT_POINTER_MOVE = 3,
    SGL_HOST_EVENT_MOUSE_BUTTON = 4,
    SGL_HOST_EVENT_SCROLL = 5,
    SGL_HOST_EVENT_RESIZE = 6,
    SGL_HOST_EVENT_FOCUS = 7,
    SGL_HOST_EVENT_OCCLUDED = 8,
    SGL_HOST_EVENT_CLOSE = 9,
};

typedef struct {
    WGPUQuerySet query;
    WGPUBuffer resolve;
    WGPUBuffer readback;
    uint32_t capacity;
    uint32_t count;
    int32_t state; // 0=IDLE 1=RUNNING 2=RESOLVABLE 3=MAPPING 4=READABLE 5=FAILED
} SglHostTimingSlot;

typedef struct {
    WGPUInstance instance;
    WGPUSurface surface;
    WGPUAdapter adapter;
    WGPUDevice device;
    WGPUQueue queue;
    atomic_bool failed;
    bool has_timestamps;
    float timestamp_period;
    uint32_t max_texture_2d;
    SglHostTimingSlot timings[SGL_HOST_TIMING_SLOTS];
    uint32_t timing_first;
    uint32_t timing_busy;
    uint32_t timing_capacity;
} SglGpuHost;

typedef struct {
    uint32_t kind;
    uint32_t a;
    uint32_t b;
    uint32_t c;
    float x;
    float y;
    float dx;
    float dy;
} SglHostEvent;

typedef struct {
    uint64_t encoder;
    uint64_t target_view;
    uint32_t width;
    uint32_t height;
    float scale;
    uint32_t format;
} SglHostFrame;

typedef struct {
    uint32_t submitted;
    uint32_t presented;
    uint32_t ok;
    uint32_t _pad;
} SglHostFrameResult;

// Internal C helpers shared between gpu_host.c and window_macos.m.
WGPUSurface sgl_host_create_metal_surface(WGPUInstance instance, void *layer);
SglGpuHost *sgl_host_gpu_open_internal(void *metal_layer);
void sgl_host_gpu_close_internal(SglGpuHost *host);

// FFI exports consumed by host.blood.
uint64_t sgl_host_gpu_open_headless(void);
void sgl_host_gpu_close(uint64_t host);
uint64_t sgl_host_gpu_device(uint64_t host);
uint64_t sgl_host_gpu_queue(uint64_t host);
int32_t sgl_host_gpu_error(uint64_t host);
void sgl_host_gpu_clear_error(uint64_t host);
int32_t sgl_host_gpu_has_timestamps(uint64_t host);
float sgl_host_gpu_timestamp_period(uint64_t host);
uint32_t sgl_host_gpu_max_texture_2d(uint64_t host);
void sgl_host_gpu_poll(uint64_t host, int32_t wait);
uint64_t sgl_host_encoder_new(uint64_t host);
// Consumes encoder. Returns 1 iff wgpuQueueSubmit actually ran.
int32_t sgl_host_encoder_submit(uint64_t host, uint64_t encoder);
void sgl_host_encoder_drop(uint64_t encoder);
int32_t sgl_host_read_buffer(uint64_t host, uint64_t buffer, uint64_t size, uint8_t *dst, size_t length);
uint64_t sgl_host_now_ns(void);

int32_t sgl_host_timing_init(uint64_t host, uint32_t query_capacity);
int32_t sgl_host_timing_poll(uint64_t host);
uint64_t sgl_host_timing_acquire(uint64_t host, uint32_t *out_slot);
void sgl_host_timing_mark_submitted(uint64_t host, uint32_t slot, uint32_t count);
uint32_t sgl_host_timing_read(uint64_t host, uint32_t *out_slot, uint64_t *out_ticks, size_t max_ticks);
uint32_t sgl_host_timing_busy(uint64_t host);

uint64_t sgl_host_window_open(const uint8_t *title, size_t title_len, uint32_t width, uint32_t height,
                              uint32_t min_w, uint32_t min_h, uint32_t flags);
void sgl_host_window_close(uint64_t win);
uint64_t sgl_host_window_gpu(uint64_t win);
uint32_t sgl_host_window_poll(uint64_t win, SglHostEvent *out, size_t max_events, double wait_secs);
int32_t sgl_host_window_begin_frame(uint64_t win, SglHostFrame *out);
void sgl_host_window_end_frame(uint64_t win, int32_t submit, SglHostFrameResult *out);
void sgl_host_window_toggle_fullscreen(uint64_t win);
void sgl_host_window_set_title(uint64_t win, const uint8_t *title, size_t title_len);
void sgl_host_window_size(uint64_t win, uint32_t *out_w, uint32_t *out_h);
float sgl_host_window_backing_scale(uint64_t win);
int32_t sgl_host_window_focused(uint64_t win);
int32_t sgl_host_window_occluded(uint64_t win);
uint32_t sgl_host_window_surface_format(uint64_t win);
