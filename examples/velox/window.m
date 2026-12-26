// SPDX-License-Identifier: MIT OR Apache-2.0
// The application owns the NSWindow, Metal surface and submission loop.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFAudio/AVFAudio.h>
#include "assets.h"

@interface VeloxView : NSView <NSApplicationDelegate> {
    CADisplayLink *displayLink;
    AVAudioPlayer *score;
    uint64_t host;
    uint64_t device;
    uint64_t queue;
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

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    if (blood_thread_enter() != 0) exit(1);
    self.wantsLayer = YES;
    host = sgl_host_gpu_open_metal_layer((__bridge void *)self.layer);
    if (!host) {
        fputs("Metal GPU host unavailable\n", stderr);
        exit(1);
    }
    device = sgl_host_gpu_device(host);
    queue = sgl_host_gpu_queue(host);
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
    self.window.title = [NSString stringWithFormat:@"%@ · Blood · Metal",
                         score ? @"Thalassa Sanctum" : @"Velox"];

    [self.window makeFirstResponder:self];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activate];
    displayLink = [self displayLinkWithTarget:self selector:@selector(drawFrame:)];
    [displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)configure:(NSSize)size {
    width = (uint32_t)size.width;
    height = (uint32_t)size.height;
    if (!sgl_host_surface_configure(host, width, height, SGL_FMT_BGRA8)) {
        fprintf(stderr, "Metal surface configuration failed (%u x %u)\n", width, height);
        exit(1);
    }

    if (renderer) {
        check_blood("demo_window_resize", demo_window_resize(renderer, width, height));
    } else if (score) {
        @autoreleasepool {
            renderer = load_tour(device, queue, NSBundle.mainBundle.resourceURL, width, height);
        }
    } else {
        uint64_t coast = solid(device, queue, SGL_FMT_RGBA8, (uint8_t[]){255, 255, 255, 255});
        renderer = demo_window_create(device, queue, coast, width, height);
        check_blood("demo_window_create", renderer);
        sgl_release(SGL_KIND_VIEW, coast);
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
    if ((uint32_t)size.width != width || (uint32_t)size.height != height) [self configure:size];
    if (paused && !dirty) return;

    uint64_t encoder = 0, target = 0;
    int32_t status = sgl_host_surface_begin_frame(host, &encoder, &target);
    if (status == 0) return;
    if (status < 0) {
        if (sgl_host_gpu_error(host)) {
            fputs("Metal drawable acquisition failed\n", stderr);
            exit(1);
        }
        width = 0;
        return;
    }

    // The score is the tour clock, including after pause, seek and loop.
    if (score) seconds = score.currentTime;
    check_blood("demo_window_frame", demo_window_frame(renderer, queue, encoder, target,
                                                       seconds, yaw, pitch, 0));
    uint32_t submitted = 0, presented = 0, ok = 0;
    sgl_host_surface_end_frame(host, 1, &submitted, &presented, &ok);
    if (!ok) {
        fputs("Metal presentation failed\n", stderr);
        exit(1);
    }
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
    sgl_host_gpu_close(host);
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
