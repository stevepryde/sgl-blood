// SPDX-License-Identifier: MIT OR Apache-2.0
// The application owns the NSWindow, Metal surface and submission loop.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFAudio/AVFAudio.h>
#include "assets.h"

@interface VeloxView : NSView <NSApplicationDelegate> {
    CADisplayLink *displayLink;
    AVAudioPlayer *score;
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
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    if (event.keyCode == 53) [self.window performClose:nil];
    else if ([key isEqualToString:@" "]) {
        if (!event.isARepeat) {
            paused = !paused;
            if (paused) [score pause];
        }
    } else if (score && [key isEqualToString:@"m"]) {
        if (!event.isARepeat) score.volume = score.volume ? 0.0 : 1.0;
    } else if (score && [key isEqualToString:@"r"]) {
        yaw = pitch = 0;
        score.currentTime = 0;
        dirty = YES;
    } else if (score && (event.keyCode == 123 || event.keyCode == 124)) {
        double jump = event.keyCode == 123 ? -5.0 : 5.0;
        score.currentTime = fmod(score.currentTime + jump + score.duration, score.duration);
        dirty = YES;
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
    NSBundle *bundle = NSBundle.mainBundle;
    if ([bundle objectForInfoDictionaryKey:@"ThalassaTour"]) {
        NSURL *url = [bundle URLForResource:@"score" withExtension:@"wav"];
        NSError *error = nil;
        if (url) score = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&error];
        if (!score || ![score prepareToPlay]) {
            fprintf(stderr, "Cannot prepare score.wav: %s\n", error.localizedDescription.UTF8String ?: "missing audio");
            exit(1);
        }
        score.numberOfLoops = -1;
    }
    self.window.title = [NSString stringWithFormat:@"%@ · Blood · Metal — %.*s",
                         score ? @"Thalassa Sanctum" : @"Velox",
                         (int)info.device.length, info.device.data];
    wgpuAdapterInfoFreeMembers(info);
    device = request_device(instance, adapter, false);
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
        check_blood("demo_window_resize", demo_window_resize(renderer, width, height));
    } else if (score) {
        @autoreleasepool {
            renderer = load_tour(device, queue, NSBundle.mainBundle.resourceURL, width, height);
        }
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
    if (!score && !paused && lastTick) seconds += now - lastTick;
    lastTick = now;
    if (!(self.window.occlusionState & NSWindowOcclusionStateVisible)) {
        if (score.playing) [score pause];
        return;
    }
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

    // The score is the tour clock, including after pause, seek and loop.
    if (score) seconds = score.currentTime;
    WGPUTextureView target = wgpuTextureCreateView(frame.texture, NULL);
    WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(device, NULL);
    check_blood("demo_window_frame", demo_window_frame(renderer, HANDLE(queue), HANDLE(encoder),
                                                       HANDLE(target), seconds, yaw, pitch, 0));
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
    if (score && !paused && !score.playing && ![score play]) {
        fputs("Cannot start Thalassa playback\n", stderr);
        exit(1);
    }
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
    [score stop];
    if (renderer) {
        demo_window_drop(renderer);
        check_blood("demo_window_drop", 1);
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
        BOOL tour = [NSBundle.mainBundle objectForInfoDictionaryKey:@"ThalassaTour"] != nil;
        NSString *name = tour ? @"Thalassa" : @"Velox";
        NSMenu *menu = [[NSMenu alloc] init];
        NSMenuItem *app = [menu addItemWithTitle:name action:NULL keyEquivalent:@""];
        app.submenu = [[NSMenu alloc] initWithTitle:name];
        [app.submenu addItemWithTitle:[@"Quit " stringByAppendingString:name] action:@selector(terminate:) keyEquivalent:@"q"];
        NSApp.mainMenu = menu;

        NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                  NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
        NSWindow *window __attribute__((objc_precise_lifetime)) =
            [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, tour ? 960 : 1024, tour ? 540 : 640)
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
