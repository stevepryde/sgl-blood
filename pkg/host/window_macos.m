// SPDX-License-Identifier: MIT OR Apache-2.0
// Pull-based macOS AppKit + CAMetalLayer + WGPUSurface host for Blood games.
// Blood's main() drives the loop; no [NSApp run] callback inversion required.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <IOKit/hidsystem/IOLLEvent.h>
#include "gpu_host.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    EVENT_QUEUE_CAP = 512,
    FLAG_FULLSCREEN = 1,
    FLAG_SRGB_SURFACE = 2,
    FLAG_FIXED_SIZE = 4,
};

typedef struct SglWindowHost SglWindowHost;

@interface SglHostView : NSView <NSWindowDelegate> {
@public
    SglWindowHost *owner;
}
@end

struct SglWindowHost {
    NSWindow *window;
    SglHostView *view;
    SglGpuHost *gpu;
    uint32_t width;
    uint32_t height;
    float scale;
    uint32_t format_code; // 3 = BGRA8Unorm, 4 = BGRA8UnormSrgb
    WGPUTextureFormat wgpu_format;
    bool configured;
    bool focused;
    bool occluded;
    bool close_requested;
    // Active frame owned between begin_frame and end_frame.
    WGPUTexture frame_texture;
    WGPUTextureView frame_view;
    WGPUCommandEncoder frame_encoder;
    // Ring buffer of pull events.
    SglHostEvent events[EVENT_QUEUE_CAP];
    uint32_t ev_head;
    uint32_t ev_count;
};

static void push_event(SglWindowHost *w, SglHostEvent ev) {
    if (!w) return;
    if (w->ev_count == EVENT_QUEUE_CAP) {
        // Drop oldest event rather than losing newer focus/close/resize state.
        w->ev_head = (w->ev_head + 1) % EVENT_QUEUE_CAP;
        w->ev_count--;
    }
    uint32_t tail = (w->ev_head + w->ev_count) % EVENT_QUEUE_CAP;
    w->events[tail] = ev;
    w->ev_count++;
}

static bool configure_surface(SglWindowHost *w, uint32_t width, uint32_t height, float scale) {
    if (!w || !w->gpu || !w->gpu->device || !w->gpu->surface || !width || !height) return false;
    if (width > w->gpu->max_texture_2d || height > w->gpu->max_texture_2d) {
        fputs("sgl.host: requested surface exceeds device maxTextureDimension2D\n", stderr);
        return false;
    }
    w->width = width;
    w->height = height;
    w->scale = scale > 0.0f ? scale : 1.0f;
    WGPUSurfaceConfiguration config = WGPU_SURFACE_CONFIGURATION_INIT;
    config.device = w->gpu->device;
    config.format = w->wgpu_format;
    config.width = width;
    config.height = height;
    config.presentMode = WGPUPresentMode_Fifo;
    config.alphaMode = WGPUCompositeAlphaMode_Opaque;
    wgpuSurfaceConfigure(w->gpu->surface, &config);
    w->configured = !atomic_load(&w->gpu->failed);
    return w->configured;
}

@implementation SglHostView
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isFlipped { return YES; }

- (void)emitKey:(NSEvent *)e down:(BOOL)down {
    if (!owner) return;
    bool repeat = e.type != NSEventTypeFlagsChanged && e.isARepeat;
    uint32_t mods = (uint32_t)(e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask);
    push_event(owner, (SglHostEvent){
        .kind = SGL_HOST_EVENT_KEY,
        .a = e.keyCode,
        .b = (down ? 1u : 0u) | (repeat ? 2u : 0u),
        .c = mods,
    });
}

- (void)keyDown:(NSEvent *)e {
    [self emitKey:e down:YES];
    if (!owner) return;
    if (!(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagFunction))) {
        NSString *chars = e.characters;
        NSUInteger len = chars.length;
        for (NSUInteger i = 0; i < len; ) {
            UTF32Char cp = 0;
            unichar c = [chars characterAtIndex:i];
            if (c >= 0xD800 && c <= 0xDBFF && i + 1 < len) {
                unichar lo = [chars characterAtIndex:i + 1];
                if (lo >= 0xDC00 && lo <= 0xDFFF) {
                    cp = 0x10000 + (((UTF32Char)(c - 0xD800) << 10) | (UTF32Char)(lo - 0xDC00));
                    i += 2;
                } else { i += 1; continue; }
            } else {
                cp = (UTF32Char)c;
                i += 1;
            }
            if (cp >= 32 && cp != 127) {
                push_event(owner, (SglHostEvent){.kind = SGL_HOST_EVENT_TEXT, .a = (uint32_t)cp});
            }
        }
    }
}

- (void)keyUp:(NSEvent *)e { [self emitKey:e down:NO]; }

- (void)flagsChanged:(NSEvent *)e {
    NSEventModifierFlags bit;
    switch (e.keyCode) {
        case 54: bit = NX_DEVICERCMDKEYMASK; break;
        case 55: bit = NX_DEVICELCMDKEYMASK; break;
        case 56: bit = NX_DEVICELSHIFTKEYMASK; break;
        case 60: bit = NX_DEVICERSHIFTKEYMASK; break;
        case 58: bit = NX_DEVICELALTKEYMASK; break;
        case 61: bit = NX_DEVICERALTKEYMASK; break;
        case 59: bit = NX_DEVICELCTLKEYMASK; break;
        case 62: bit = NX_DEVICERCTLKEYMASK; break;
        case 57: bit = NSEventModifierFlagCapsLock; break;
        default: bit = NSEventModifierFlagFunction; break;
    }
    [self emitKey:e down:(e.modifierFlags & bit) != 0];
}

- (void)emitPointer:(NSEvent *)e button:(int32_t)button down:(BOOL)down {
    if (!owner || NSIsEmptyRect(self.bounds)) return;
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    uint32_t buttons = (uint32_t)NSEvent.pressedMouseButtons;
    if (button >= 0) {
        push_event(owner, (SglHostEvent){
            .kind = SGL_HOST_EVENT_MOUSE_BUTTON,
            .a = (uint32_t)button,
            .b = down ? 1u : 0u,
            .c = buttons,
            .x = (float)p.x,
            .y = (float)p.y,
        });
    } else {
        push_event(owner, (SglHostEvent){
            .kind = SGL_HOST_EVENT_POINTER_MOVE,
            .c = buttons,
            .x = (float)p.x,
            .y = (float)p.y,
            .dx = (float)e.deltaX,
            .dy = (float)e.deltaY,
        });
    }
}

- (void)mouseDown:(NSEvent *)e { [self emitPointer:e button:0 down:YES]; }
- (void)mouseUp:(NSEvent *)e { [self emitPointer:e button:0 down:NO]; }
- (void)rightMouseDown:(NSEvent *)e { [self emitPointer:e button:1 down:YES]; }
- (void)rightMouseUp:(NSEvent *)e { [self emitPointer:e button:1 down:NO]; }
- (void)otherMouseDown:(NSEvent *)e { [self emitPointer:e button:(int32_t)e.buttonNumber down:YES]; }
- (void)otherMouseUp:(NSEvent *)e { [self emitPointer:e button:(int32_t)e.buttonNumber down:NO]; }
- (void)mouseMoved:(NSEvent *)e { [self emitPointer:e button:-1 down:NO]; }
- (void)mouseDragged:(NSEvent *)e { [self emitPointer:e button:-1 down:NO]; }
- (void)rightMouseDragged:(NSEvent *)e { [self emitPointer:e button:-1 down:NO]; }
- (void)otherMouseDragged:(NSEvent *)e { [self emitPointer:e button:-1 down:NO]; }

- (void)scrollWheel:(NSEvent *)e {
    if (!owner) return;
    CGFloat scale = e.hasPreciseScrollingDeltas ? self.window.backingScaleFactor / 64.0 : 1.0;
    push_event(owner, (SglHostEvent){
        .kind = SGL_HOST_EVENT_SCROLL,
        .dx = (float)(e.scrollingDeltaX * scale),
        .dy = (float)(e.scrollingDeltaY * scale),
    });
}

- (void)windowDidBecomeKey:(NSNotification *)note {
    (void)note;
    if (!owner) return;
    owner->focused = true;
    push_event(owner, (SglHostEvent){.kind = SGL_HOST_EVENT_FOCUS, .a = 1});
}

- (void)windowDidResignKey:(NSNotification *)note {
    (void)note;
    if (!owner) return;
    owner->focused = false;
    push_event(owner, (SglHostEvent){.kind = SGL_HOST_EVENT_FOCUS, .a = 0});
}

- (void)windowDidChangeOcclusionState:(NSNotification *)note {
    (void)note;
    if (!owner) return;
    bool occ = !(self.window.occlusionState & NSWindowOcclusionStateVisible);
    owner->occluded = occ;
    push_event(owner, (SglHostEvent){.kind = SGL_HOST_EVENT_OCCLUDED, .a = occ ? 1u : 0u});
}

- (void)windowDidResize:(NSNotification *)note {
    (void)note;
    if (!owner) return;
    NSSize backing = [self convertRectToBacking:self.bounds].size;
    float scale = (float)MAX(1.0, self.window.backingScaleFactor);
    uint32_t bw = (uint32_t)MAX(1.0, backing.width);
    uint32_t bh = (uint32_t)MAX(1.0, backing.height);
    if (bw != owner->width || bh != owner->height || scale != owner->scale) {
        owner->configured = false;
        push_event(owner, (SglHostEvent){
            .kind = SGL_HOST_EVENT_RESIZE, .a = bw, .b = bh, .x = scale,
        });
    }
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    if (!owner) return YES;
    owner->close_requested = true;
    push_event(owner, (SglHostEvent){.kind = SGL_HOST_EVENT_CLOSE});
    return NO;
}
@end

uint64_t sgl_host_window_open(const uint8_t *title, size_t title_len, uint32_t width, uint32_t height,
                              uint32_t min_w, uint32_t min_h, uint32_t flags) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSString *appName = NSProcessInfo.processInfo.processName;
        if (!NSApp.mainMenu) {
            NSMenu *menu = [[NSMenu alloc] init];
            NSMenuItem *item = [menu addItemWithTitle:appName action:NULL keyEquivalent:@""];
            item.submenu = [[NSMenu alloc] initWithTitle:appName];
            [item.submenu addItemWithTitle:[@"Quit " stringByAppendingString:appName]
                                   action:@selector(performClose:) keyEquivalent:@"q"];
            NSApp.mainMenu = menu;
        }
        [NSApp finishLaunching];

        SglWindowHost *w = calloc(1, sizeof *w);
        if (!w) return 0;

        NSScreen *screen = NSScreen.mainScreen;
        double backing = screen ? MAX(1.0, screen.backingScaleFactor) : 1.0;
        double lw = width ? (double)width / backing : 1024.0;
        double lh = height ? (double)height / backing : 640.0;
        if (screen) {
            NSSize avail = screen.visibleFrame.size;
            double fit = fmin(1.0, fmin(avail.width * 0.94 / lw, avail.height * 0.90 / lh));
            lw *= fit;
            lh *= fit;
        }
        NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
        if (!(flags & FLAG_FIXED_SIZE)) style |= NSWindowStyleMaskResizable;

        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, lw, lh)
                                                       styleMask:style
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        if (!window) { free(w); return 0; }
        window.releasedWhenClosed = NO;
        if (title && title_len) {
            NSString *nsTitle = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
            window.title = nsTitle ?: appName;
        } else {
            window.title = appName;
        }
        window.contentMinSize = NSMakeSize(min_w ? min_w : 320, min_h ? min_h : 200);
        window.acceptsMouseMovedEvents = YES;

        SglHostView *view = [[SglHostView alloc] initWithFrame:window.contentView.bounds];
        view->owner = w;
        view.wantsLayer = YES;
        window.contentView = view;
        window.delegate = view;
        [window center];

        w->window = window;
        w->view = view;
        w->format_code = (flags & FLAG_SRGB_SURFACE) ? 4u : 3u;
        w->wgpu_format = (flags & FLAG_SRGB_SURFACE) ? WGPUTextureFormat_BGRA8UnormSrgb : WGPUTextureFormat_BGRA8Unorm;
        w->gpu = sgl_host_gpu_open_internal((__bridge void *)view.layer);
        if (!w->gpu) {
            view->owner = NULL;
            window.delegate = nil;
            [window close];
            free(w);
            return 0;
        }

        [window makeFirstResponder:view];
        [window makeKeyAndOrderFront:nil];
        [NSApp activate];
        if (flags & FLAG_FULLSCREEN) [window toggleFullScreen:nil];

        NSSize bsize = [view convertRectToBacking:view.bounds].size;
        uint32_t bw = (uint32_t)MAX(1.0, bsize.width);
        uint32_t bh = (uint32_t)MAX(1.0, bsize.height);
        float scale = (float)MAX(1.0, window.backingScaleFactor);
        if (!configure_surface(w, bw, bh, scale)) {
            sgl_host_window_close(SGL_HOST_HANDLE(w));
            return 0;
        }
        w->focused = window.isKeyWindow;
        w->occluded = false;
        return SGL_HOST_HANDLE(w);
    }
}

void sgl_host_window_close(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)handle;
    if (!w) return;
    @autoreleasepool {
        if (w->frame_encoder) { wgpuCommandEncoderRelease(w->frame_encoder); w->frame_encoder = NULL; }
        if (w->frame_view) { wgpuTextureViewRelease(w->frame_view); w->frame_view = NULL; }
        if (w->frame_texture) { wgpuTextureRelease(w->frame_texture); w->frame_texture = NULL; }
        if (w->gpu) {
            if (w->configured && w->gpu->surface) wgpuSurfaceUnconfigure(w->gpu->surface);
            sgl_host_gpu_close_internal(w->gpu);
            w->gpu = NULL;
        }
        if (w->view) w->view->owner = NULL;
        if (w->window) {
            w->window.delegate = nil;
            [w->window close];
            w->window = nil;
        }
        w->view = nil;
        free(w);
    }
}

uint64_t sgl_host_window_gpu(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)handle;
    return w ? SGL_HOST_HANDLE(w->gpu) : 0;
}

uint32_t sgl_host_window_poll(uint64_t handle, SglHostEvent *out, size_t max_events, double wait_secs) {
    SglWindowHost *w = (SglWindowHost *)handle;
    if (!w) return 0;
    @autoreleasepool {
        NSDate *until = wait_secs > 0.0 ? [NSDate dateWithTimeIntervalSinceNow:wait_secs] : [NSDate distantPast];
        NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
        while (ev) {
            [NSApp sendEvent:ev];
            ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate distantPast] inMode:NSDefaultRunLoopMode dequeue:YES];
        }
        [NSApp updateWindows];
    }
    uint32_t n = 0;
    while (n < max_events && w->ev_count > 0) {
        if (out) out[n] = w->events[w->ev_head];
        w->ev_head = (w->ev_head + 1) % EVENT_QUEUE_CAP;
        w->ev_count--;
        n++;
    }
    return n;
}

int32_t sgl_host_window_begin_frame(uint64_t handle, SglHostFrame *out) {
    SglWindowHost *w = (SglWindowHost *)handle;
    if (!w || !w->gpu || !w->view || !out) return -1;
    if (w->frame_texture || w->frame_encoder || w->frame_view) return -1;
    if (atomic_load(&w->gpu->failed)) return -1;
    if (w->occluded) return 0;

    @autoreleasepool {
        NSSize bsize = [w->view convertRectToBacking:w->view.bounds].size;
        if (bsize.width < 1.0 || bsize.height < 1.0) return 0;
        uint32_t bw = (uint32_t)bsize.width;
        uint32_t bh = (uint32_t)bsize.height;
        float scale = (float)MAX(1.0, w->window.backingScaleFactor);
        if (!w->configured || bw != w->width || bh != w->height || scale != w->scale) {
            if (!configure_surface(w, bw, bh, scale)) return -1;
        }

        WGPUSurfaceTexture st = WGPU_SURFACE_TEXTURE_INIT;
        wgpuSurfaceGetCurrentTexture(w->gpu->surface, &st);
        if ((uint32_t)st.status == WGPUSurfaceGetCurrentTextureStatus_Occluded) return 0;
        switch (st.status) {
            case WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal:
            case WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal:
                break;
            case WGPUSurfaceGetCurrentTextureStatus_Timeout:
                return 0;
            case WGPUSurfaceGetCurrentTextureStatus_Outdated:
                w->configured = false;
                return 0;
            case WGPUSurfaceGetCurrentTextureStatus_Lost:
                wgpuSurfaceRelease(w->gpu->surface);
                w->gpu->surface = sgl_host_create_metal_surface(w->gpu->instance, (__bridge void *)w->view.layer);
                w->configured = false;
                return w->gpu->surface ? 0 : -1;
            default:
                fprintf(stderr, "sgl.host: unexpected drawable status %d\n", st.status);
                return -1;
        }
        WGPUTextureView view = wgpuTextureCreateView(st.texture, NULL);
        WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(w->gpu->device, NULL);
        if (!view || !enc || atomic_load(&w->gpu->failed)) {
            if (enc) wgpuCommandEncoderRelease(enc);
            if (view) wgpuTextureViewRelease(view);
            wgpuTextureRelease(st.texture);
            return -1;
        }
        w->frame_texture = st.texture;
        w->frame_view = view;
        w->frame_encoder = enc;
        *out = (SglHostFrame){
            .encoder = SGL_HOST_HANDLE(enc),
            .target_view = SGL_HOST_HANDLE(view),
            .width = w->width,
            .height = w->height,
            .scale = w->scale,
            .format = w->format_code,
        };
        return 1;
    }
}

void sgl_host_window_end_frame(uint64_t handle, int32_t submit, SglHostFrameResult *out) {
    SglWindowHost *w = (SglWindowHost *)handle;
    SglHostFrameResult res = {0};
    if (!w || !w->gpu) {
        if (out) *out = res;
        return;
    }
    bool submitted = false;
    if (w->frame_encoder) {
        uint64_t enc = SGL_HOST_HANDLE(w->frame_encoder);
        w->frame_encoder = NULL;
        if (submit) submitted = sgl_host_encoder_submit(SGL_HOST_HANDLE(w->gpu), enc) != 0;
        else sgl_host_encoder_drop(enc);
    }
    bool presented = false;
    bool gpu_ok = !atomic_load(&w->gpu->failed);
    if (submitted && gpu_ok && w->gpu->surface) {
        presented = wgpuSurfacePresent(w->gpu->surface) == WGPUStatus_Success;
    }
    if (w->frame_view) { wgpuTextureViewRelease(w->frame_view); w->frame_view = NULL; }
    if (w->frame_texture) { wgpuTextureRelease(w->frame_texture); w->frame_texture = NULL; }
    res.submitted = submitted ? 1u : 0u;
    res.presented = presented ? 1u : 0u;
    res.ok = (gpu_ok && (!submit || (submitted && presented))) ? 1u : 0u;
    if (out) *out = res;
}

void sgl_host_window_toggle_fullscreen(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)handle;
    if (!w || !w->window) return;
    @autoreleasepool { [w->window toggleFullScreen:nil]; }
}

void sgl_host_window_set_title(uint64_t handle, const uint8_t *title, size_t title_len) {
    SglWindowHost *w = (SglWindowHost *)handle;
    if (!w || !w->window || !title) return;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        if (s) w->window.title = s;
    }
}

void sgl_host_window_size(uint64_t handle, uint32_t *out_w, uint32_t *out_h) {
    SglWindowHost *w = (SglWindowHost *)handle;
    if (out_w) *out_w = w ? w->width : 0;
    if (out_h) *out_h = w ? w->height : 0;
}

float sgl_host_window_backing_scale(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)handle;
    return w ? w->scale : 1.0f;
}

int32_t sgl_host_window_focused(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)handle;
    return (w && w->focused) ? 1 : 0;
}

int32_t sgl_host_window_occluded(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)handle;
    return (w && w->occluded) ? 1 : 0;
}

uint32_t sgl_host_window_surface_format(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)handle;
    return w ? w->format_code : 3u;
}
