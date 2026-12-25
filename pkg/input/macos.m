// SPDX-License-Identifier: MIT OR Apache-2.0
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <CoreHaptics/CoreHaptics.h>

typedef struct { uint64_t uid; uint32_t kind, control; float value; } Update;
enum { Connect, Disconnect, Down, Up, Axis };
static NSUInteger owners;
static BOOL previousMonitoring;

API_AVAILABLE(macos(11.3))
@interface SGLMotor : NSObject
@property(nonatomic, strong) CHHapticEngine *engine;
@property(nonatomic, strong) id<CHHapticPatternPlayer> player;
@end

@implementation SGLMotor
- (BOOL)play:(float)value seconds:(double)seconds {
    if (!value || !seconds) return YES;
    if (![_engine startAndReturnError:nil]) return NO;
    CHHapticEventParameter *level = [[CHHapticEventParameter alloc]
        initWithParameterID:CHHapticEventParameterIDHapticIntensity value:value];
    CHHapticEvent *event = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
        parameters:@[level] relativeTime:0 duration:seconds];
    CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:@[event] parameters:@[] error:nil];
    if (!pattern) return NO;
    _player = [_engine createPlayerWithPattern:pattern error:nil];
    return [_player startAtTime:CHHapticTimeImmediate error:nil];
}
- (void)stop {
    [_player stopAtTime:CHHapticTimeImmediate error:nil];
    _player = nil;
}
- (void)dealloc { [_engine stopWithCompletionHandler:nil]; }
@end

API_AVAILABLE(macos(11.3))
@interface SGLPad : NSObject
@property(nonatomic) uint64_t uid;
@property(nonatomic, strong) GCController *controller;
@property(nonatomic, strong) NSMutableArray<void (^)(void)> *cleanup;
@property(nonatomic, strong) SGLMotor *left, *right;
@end

@implementation SGLPad
- (void)detach {
    for (void (^remove)(void) in _cleanup) remove();
    [_cleanup removeAllObjects];
    [_left stop];
    [_right stop];
    _left = _right = nil;
}
- (BOOL)play:(float)strong weak:(float)weak seconds:(double)seconds {
    GCDeviceHaptics *h = _controller.haptics;
    if (!h) return NO;
    [_left stop];
    [_right stop];
    NSSet *locations = h.supportedLocalities;
    BOOL split = [locations containsObject:GCHapticsLocalityLeftHandle] &&
                 [locations containsObject:GCHapticsLocalityRightHandle];
    if (!seconds) return YES;
    if (!_left) {
        _left = [SGLMotor new];
        _left.engine = [h createEngineWithLocality:split ? GCHapticsLocalityLeftHandle : GCHapticsLocalityDefault];
        if (split) {
            _right = [SGLMotor new];
            _right.engine = [h createEngineWithLocality:GCHapticsLocalityRightHandle];
        }
        if (split && (!_left.engine || !_right.engine)) {
            _right = nil;
            _left.engine = [h createEngineWithLocality:GCHapticsLocalityDefault];
        }
        if (!_left.engine) { _left = nil; return NO; }
    }
    if (!_right) return [_left play:fmaxf(strong, weak) seconds:seconds];
    if ([_left play:strong seconds:seconds] && [_right play:weak seconds:seconds]) return YES;
    [_left stop];
    [_right stop];
    return NO;
}
@end

API_AVAILABLE(macos(11.3))
@interface SGLInput : NSObject
@property(nonatomic, strong) NSMutableArray<SGLPad *> *pads;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *names;
@property(nonatomic, strong) NSMutableData *queue;
@property(nonatomic) NSUInteger readIndex, count;
@property(nonatomic) uint64_t serial;
@property(nonatomic, strong) id connected, disconnected;
@end

@implementation SGLInput
- (void)send:(Update)update {
    @synchronized (self) {
        if (_count * sizeof(Update) == _queue.length)
            [_queue increaseLengthBy:MAX(_queue.length, 32 * sizeof(Update))];
        ((Update *)_queue.mutableBytes)[_count++] = update;
    }
}
- (void)connect:(GCController *)controller {
    GCExtendedGamepad *p = controller.extendedGamepad;
    if (!p) return;
    for (SGLPad *old in _pads) if (old.controller == controller) return;
    SGLPad *pad = [SGLPad new];
    pad.controller = controller;
    pad.cleanup = [NSMutableArray new];
    [_pads addObject:pad];
    uint64_t uid = pad.uid = ++_serial;
    _names[@(uid)] = controller.vendorName ?: @"Controller";
    [self send:(Update){uid, Connect, 0, 0}];
    __weak SGLInput *owner = self;
    GCControllerButtonInput *buttons[] = {
        p.buttonA, p.buttonB, p.buttonX, p.buttonY, p.leftShoulder, p.rightShoulder,
        p.leftTrigger, p.rightTrigger, p.buttonOptions, p.buttonMenu, p.leftThumbstickButton,
        p.rightThumbstickButton, p.dpad.up, p.dpad.down, p.dpad.left, p.dpad.right, p.buttonHome
    };
    for (uint32_t i = 0; i < 17; ++i) {
        GCControllerButtonInput *button = buttons[i];
        if (!button) continue;
        GCControllerButtonValueChangedHandler handler = ^(GCControllerButtonInput *b, float v, BOOL down) {
            (void)b; (void)v;
            [owner send:(Update){uid, down ? Down : Up, i, 0}];
        };
        button.pressedChangedHandler = handler;
        [pad.cleanup addObject:^{ if (button.pressedChangedHandler == handler) button.pressedChangedHandler = nil; }];
        if (button.isPressed) [self send:(Update){uid, Down, i, 0}];
    }
    GCControllerAxisInput *axes[] = {p.leftThumbstick.xAxis, p.leftThumbstick.yAxis,
                                    p.rightThumbstick.xAxis, p.rightThumbstick.yAxis};
    for (uint32_t i = 0; i < 4; ++i) {
        GCControllerAxisInput *axis = axes[i];
        GCControllerAxisValueChangedHandler handler = ^(GCControllerAxisInput *a, float v) {
            (void)a;
            [owner send:(Update){uid, Axis, i, v}];
        };
        axis.valueChangedHandler = handler;
        [pad.cleanup addObject:^{ if (axis.valueChangedHandler == handler) axis.valueChangedHandler = nil; }];
        [self send:(Update){uid, Axis, i, axis.value}];
    }
    for (uint32_t i = 4; i < 6; ++i) {
        GCControllerButtonInput *trigger = buttons[i+2];
        GCControllerButtonValueChangedHandler handler = ^(GCControllerButtonInput *b, float v, BOOL down) {
            (void)b; (void)down;
            [owner send:(Update){uid, Axis, i, v}];
        };
        trigger.valueChangedHandler = handler;
        [pad.cleanup addObject:^{ if (trigger.valueChangedHandler == handler) trigger.valueChangedHandler = nil; }];
        float tv = trigger.value;
        if (isfinite(tv) && tv > 0.0f) {
            [self send:(Update){uid, Axis, i, tv > 1.0f ? 1.0f : tv}];
        }
    }
}
- (void)disconnect:(GCController *)controller {
    for (SGLPad *pad in _pads) {
        if (pad.controller != controller) continue;
        [pad detach];
        [self send:(Update){pad.uid, Disconnect, 0, 0}];
        [_pads removeObject:pad];
        return;
    }
}
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _pads = [NSMutableArray new];
    _names = [NSMutableDictionary new];
    _queue = [NSMutableData new];
    if (owners++ == 0) {
        previousMonitoring = GCController.shouldMonitorBackgroundEvents;
        GCController.shouldMonitorBackgroundEvents = YES;
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    __weak SGLInput *owner = self;
    _connected = [center addObserverForName:GCControllerDidConnectNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){ [owner connect:n.object]; }];
    _disconnected = [center addObserverForName:GCControllerDidDisconnectNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){ [owner disconnect:n.object]; }];
    for (GCController *controller in GCController.controllers) [self connect:controller];
    return self;
}
- (void)shutdown {
    [NSNotificationCenter.defaultCenter removeObserver:_connected];
    [NSNotificationCenter.defaultCenter removeObserver:_disconnected];
    for (SGLPad *pad in _pads) [pad detach];
    if (--owners == 0) GCController.shouldMonitorBackgroundEvents = previousMonitoring;
}
@end

static NSMutableDictionary<NSNumber *, SGLInput *> *liveOwners(void) {
    static NSMutableDictionary<NSNumber *, SGLInput *> *table = nil;
    if (!table) table = [NSMutableDictionary new];
    return table;
}
static uint64_t nextOwnerHandle = 2;

uint64_t sgl_input_open(void) {
    if (!NSThread.isMainThread) return 0;
    if (@available(macOS 11.3, *)) {
        @autoreleasepool {
            SGLInput *owner = [SGLInput new];
            if (!owner) return 1;
            uint64_t handle = nextOwnerHandle++;
            if (handle < 2) handle = nextOwnerHandle = 2, nextOwnerHandle++;
            liveOwners()[@(handle)] = owner;
            return handle;
        }
    }
    return 1;
}

// Zero means empty. Otherwise return one plus the number of UTF-8 name bytes.
uint64_t sgl_input_next(uint64_t handle, Update *out, uint8_t *name, size_t capacity) {
    if (!NSThread.isMainThread) return 0;
    if (@available(macOS 11.3, *)) {
        SGLInput *s = liveOwners()[@(handle)];
        if (!s) return 0;
        @synchronized (s) {
            if (s.readIndex == s.count) return 0;
            *out = ((const Update *)s.queue.bytes)[s.readIndex++];
            if (s.readIndex == s.count) s.readIndex = s.count = 0;
        }
        if (out->kind == Connect) {
            NSString *label = s.names[@(out->uid)];
            [s.names removeObjectForKey:@(out->uid)];
            if ([label getCString:(char *)name maxLength:capacity encoding:NSUTF8StringEncoding])
                return 1 + strlen((char *)name);
        }
        return 1;
    }
    return 0;
}

bool sgl_input_rumble(uint64_t handle, uint64_t uid, float strong, float weak, int64_t ns) {
    if (!NSThread.isMainThread) return false;
    if (@available(macOS 11.3, *)) {
        SGLInput *s = liveOwners()[@(handle)];
        if (!s) return false;
        for (SGLPad *pad in s.pads)
            if (pad.uid == uid) return [pad play:strong weak:weak seconds:ns / 1e9];
    }
    return false;
}

void sgl_input_close(uint64_t handle) {
    if (@available(macOS 11.3, *)) {
        void (^closeBlock)(void) = ^{
            SGLInput *s = liveOwners()[@(handle)];
            if (!s) return;
            [liveOwners() removeObjectForKey:@(handle)];
            [s shutdown];
        };
        if (NSThread.isMainThread) closeBlock();
        else dispatch_async(dispatch_get_main_queue(), closeBlock);
    }
}
