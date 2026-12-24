// SPDX-License-Identifier: MIT OR Apache-2.0
// The application owns the NSWindow, Metal surface and submission loop.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include "host.h"

@interface VeloxView : NSView <NSApplicationDelegate> {
    CADisplayLink *displayLink;
    WGPUInstance instance;
    WGPUAdapter adapter;
    WGPUDevice device;
    WGPUQueue queue;
    WGPUSurface surface;
    uint64_t renderer;
    uint32_t width, height;
    BOOL paused, dirty, reportSize;
    double seconds, lastTick;
    float yaw, pitch;
}
@end

@implementation VeloxView
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)mouseDragged:(NSEvent *)event {
    yaw += event.deltaX * 0.004;
    pitch = fmax(-1.2, fmin(1.2, pitch - event.deltaY * 0.004));
    dirty = YES;
}

- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == 53) [self.window performClose:nil];
    else if ([event.charactersIgnoringModifiers isEqualToString:@" "]) {
        if (!event.isARepeat) paused = !paused;
    } else [super keyDown:event];
}

- (WGPUSurface)makeSurface {
    WGPUSurfaceSourceMetalLayer source = WGPU_SURFACE_SOURCE_METAL_LAYER_INIT;
    source.layer = (__bridge void *)self.layer;
    WGPUSurfaceDescriptor desc = WGPU_SURFACE_DESCRIPTOR_INIT;
    desc.nextInChain = &source.chain;
    return wgpuInstanceCreateSurface(instance, &desc);
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    if (blood_thread_enter() != 0) exit(1);
    self.wantsLayer = YES;
    instance = wgpuCreateInstance(NULL);
    surface = [self makeSurface];
    WGPURequestAdapterOptions options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    options.backendType = WGPUBackendType_Metal;
    options.compatibleSurface = surface;
    adapter = request_adapter(instance, &options);
    WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
    if (wgpuAdapterGetInfo(adapter, &info) != WGPUStatus_Success || info.backendType != WGPUBackendType_Metal) {
        fputs("Metal adapter unavailable\n", stderr);
        exit(1);
    }
    self.window.title = [NSString stringWithFormat:@"Velox · Blood · Metal — %.*s",
                         (int)info.device.length, info.device.data];
    wgpuAdapterInfoFreeMembers(info);
    device = request_device(instance, adapter);
    queue = wgpuDeviceGetQueue(device);

    [self.window makeFirstResponder:self];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activate];
    displayLink = [self displayLinkWithTarget:self selector:@selector(drawFrame:)];
    [displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)configure:(NSSize)size {
    width = size.width;
    height = size.height;
    WGPUSurfaceConfiguration config = WGPU_SURFACE_CONFIGURATION_INIT;
    config.device = device;
    config.format = WGPUTextureFormat_BGRA8Unorm;
    config.width = width;
    config.height = height;
    config.presentMode = WGPUPresentMode_Fifo;
    config.alphaMode = WGPUCompositeAlphaMode_Opaque;
    wgpuSurfaceConfigure(surface, &config);

    if (renderer) {
        check_blood("demo_resize", demo_resize(renderer, width, height));
    } else {
        WGPUTextureView coast = solid(device, queue, WGPUTextureFormat_RGBA8Unorm,
                                      (uint8_t[]){255, 255, 255, 255});
        renderer = demo_window_create(HANDLE(device), HANDLE(queue), HANDLE(coast), width, height);
        check_blood("demo_window_create", renderer);
        wgpuTextureViewRelease(coast);
    }
    dirty = reportSize = YES;
}

- (void)drawFrame:(CADisplayLink *)link {
    double now = link.timestamp;
    if (!paused && lastTick) seconds += now - lastTick;
    lastTick = now;
    if (!(self.window.occlusionState & NSWindowOcclusionStateVisible)) return;
    NSSize size = [self convertRectToBacking:self.bounds].size;
    if (size.width < 1 || size.height < 1) return;
    if (size.width != width || size.height != height) [self configure:size];
    if (paused && !dirty) return;

    WGPUSurfaceTexture frame = WGPU_SURFACE_TEXTURE_INIT;
    wgpuSurfaceGetCurrentTexture(surface, &frame);
    switch (frame.status) {
        case WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal:
        case WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal:
            break;
        case WGPUSurfaceGetCurrentTextureStatus_Timeout:
            return;
        case WGPUSurfaceGetCurrentTextureStatus_Lost:
            wgpuSurfaceRelease(surface);
            surface = [self makeSurface];
            width = 0;
            return;
        case WGPUSurfaceGetCurrentTextureStatus_Outdated:
            width = 0;
            return;
        default:
            fprintf(stderr, "Metal drawable acquisition failed (%d)\n", frame.status);
            exit(1);
    }

    WGPUTextureView target = wgpuTextureCreateView(frame.texture, NULL);
    WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(device, NULL);
    check_blood("demo_window_frame", demo_window_frame(renderer, HANDLE(queue), HANDLE(encoder),
                                                       HANDLE(target), seconds, yaw, pitch));
    WGPUCommandBuffer commands = wgpuCommandEncoderFinish(encoder, NULL);
    wgpuQueueSubmit(queue, 1, &commands);
    if (wgpuSurfacePresent(surface) != WGPUStatus_Success) {
        fputs("Metal presentation failed\n", stderr);
        exit(1);
    }
    wgpuCommandBufferRelease(commands);
    wgpuCommandEncoderRelease(encoder);
    wgpuTextureViewRelease(target);
    wgpuTextureRelease(frame.texture);
    if (reportSize) {
        fprintf(stderr, "%s presented %u × %u\n", self.window.title.UTF8String, width, height);
        reportSize = NO;
    }
    dirty = NO;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    (void)app;
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [displayLink invalidate];
    if (renderer) {
        demo_drop(renderer);
        check_blood("demo_drop", 1);
    }
    if (width) wgpuSurfaceUnconfigure(surface);
    wgpuSurfaceRelease(surface);
    wgpuQueueRelease(queue);
    wgpuDeviceRelease(device);
    wgpuAdapterRelease(adapter);
    wgpuInstanceRelease(instance);
    blood_thread_leave();
}
@end

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSMenu *menu = [[NSMenu alloc] init];
        NSMenuItem *app = [menu addItemWithTitle:@"Velox" action:NULL keyEquivalent:@""];
        app.submenu = [[NSMenu alloc] initWithTitle:@"Velox"];
        [app.submenu addItemWithTitle:@"Quit Velox" action:@selector(terminate:) keyEquivalent:@"q"];
        NSApp.mainMenu = menu;

        NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                  NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
        NSWindow *window __attribute__((objc_precise_lifetime)) =
            [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1024, 640)
                                        styleMask:style backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed = NO;
        window.contentMinSize = NSMakeSize(320, 200);
        VeloxView *view = [[VeloxView alloc] initWithFrame:window.contentView.bounds];
        window.contentView = view;
        [window center];
        NSApp.delegate = view;
        [NSApp run];
    }
    return 0;
}
