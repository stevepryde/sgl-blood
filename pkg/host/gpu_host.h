// SPDX-License-Identifier: MIT OR Apache-2.0
// Reusable native GPU + pull-based window host for Blood apps.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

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
    SGL_HOST_EVENT_POINTER_LOCK = 10,
};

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

// GPU + surface FFI shared by tools/metal, tools/vulkan and tools/d3d12.
uint64_t sgl_host_gpu_open_headless(void);
uint64_t sgl_host_gpu_open_metal_layer(void *metal_layer);
uint64_t sgl_host_gpu_open_xlib(void *display, uint64_t window);
uint64_t sgl_host_gpu_open_wayland(void *display, void *surface);
uint64_t sgl_host_gpu_open_win32(void *hinstance, void *hwnd);
void sgl_host_gpu_close(uint64_t host);
uint64_t sgl_host_gpu_device(uint64_t host);
uint64_t sgl_host_gpu_queue(uint64_t host);
int32_t sgl_host_gpu_error(uint64_t host);
void sgl_host_gpu_clear_error(uint64_t host);
int32_t sgl_host_gpu_has_timestamps(uint64_t host);
float sgl_host_gpu_timestamp_period(uint64_t host);
uint32_t sgl_host_gpu_max_texture_2d(uint64_t host);
void sgl_host_gpu_poll(uint64_t host, int32_t wait);
void sgl_host_capture_start(uint64_t host);
void sgl_host_capture_stop(uint64_t host);
uint64_t sgl_host_encoder_new(uint64_t host);
int32_t sgl_host_encoder_submit(uint64_t host, uint64_t encoder);
// Like submit, also counts the submission in queue_in_flight until GPU completion.
int32_t sgl_host_encoder_submit_tracked(uint64_t host, uint64_t encoder);
void sgl_host_encoder_drop(uint64_t encoder);
uint32_t sgl_host_queue_track(uint64_t host);
uint32_t sgl_host_queue_in_flight(uint64_t host);
int32_t sgl_host_read_buffer(uint64_t host, uint64_t buffer, uint64_t size, uint8_t *dst, size_t length);
uint64_t sgl_host_now_ns(void);

// Windows QPC ticks are measured since boot. Scaling the whole counter first
// wraps after just over 30 minutes at 10 MHz, even on an otherwise idle host.
static inline uint64_t sgl_qpc_ns(uint64_t ticks, uint64_t hz) {
    return (ticks / hz) * 1000000000ULL + (ticks % hz) * 1000000000ULL / hz;
}

int32_t sgl_host_timing_init(uint64_t host, uint32_t query_capacity);
int32_t sgl_host_timing_poll(uint64_t host);
// Wait for the oldest marked submission without consuming it. Zero on empty or error.
int32_t sgl_host_timing_wait(uint64_t host);
uint64_t sgl_host_timing_acquire(uint64_t host, uint32_t *out_slot);
void sgl_host_timing_mark_submitted(uint64_t host, uint32_t slot, uint32_t count);
uint32_t sgl_host_timing_read(uint64_t host, uint32_t *out_slot, uint64_t *out_ticks, size_t max_ticks);
uint32_t sgl_host_timing_busy(uint64_t host);

int32_t sgl_host_surface_configure(uint64_t host, uint32_t width, uint32_t height, uint32_t format_code);
int32_t sgl_host_surface_recreate_metal(uint64_t host, void *metal_layer);
int32_t sgl_host_surface_recreate_xlib(uint64_t host, void *display, uint64_t window);
int32_t sgl_host_surface_recreate_wayland(uint64_t host, void *display, void *surface);
int32_t sgl_host_surface_recreate_win32(uint64_t host, void *hinstance, void *hwnd);
int32_t sgl_host_surface_begin_frame(uint64_t host, uint64_t *out_encoder, uint64_t *out_view);
void sgl_host_surface_end_frame(uint64_t host, int32_t submit, uint32_t *out_submitted, uint32_t *out_presented, uint32_t *out_ok);

// Window FFI exported by window_macos.m / window_linux.c / window_win32.c.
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
void sgl_host_window_set_cursor_locked(uint64_t win, int32_t locked);
int32_t sgl_host_window_cursor_locked(uint64_t win);
int32_t sgl_host_window_focused(uint64_t win);
int32_t sgl_host_window_occluded(uint64_t win);
uint32_t sgl_host_window_surface_format(uint64_t win);
