// SPDX-License-Identifier: MIT OR Apache-2.0
#import "metal_internal.h"
#include <stdio.h>
#include <time.h>
#include <unistd.h>
@implementation SglDevice
@end
@implementation SglQueue
@end
@implementation SglHost
@end
@implementation SglEncoder
@end

#define HOST(h) SGL_OBJECT(SglHost *, h)

static void openArchive(SglDevice *d) {
    const char *path = getenv("SGL_PIPELINE_CACHE");
    if (path && (!*path || !strcmp(path, "0") || !strcmp(path, "off")))
        return;
    NSString *file =
        path ? @(path)
             : [NSHomeDirectory()
                   stringByAppendingPathComponent:@".cache/sgl-blood/metal_binary_archive.metallib"];
    d->archiveURL = [NSURL fileURLWithPath:file];
    MTLBinaryArchiveDescriptor *desc = [MTLBinaryArchiveDescriptor new];
    // Read the last run's archive, but never extend it. Metal can fail to
    // serialize a merged archive with missing vertex stages. Collect this
    // session's pipelines in a fresh archive and publish only on a cache miss.
    d->archive = [d->metal newBinaryArchiveWithDescriptor:desc error:nil];
    if (!d->archive)
        return;
    id<MTLBinaryArchive> previous = nil;
    unsigned long long size = [[NSFileManager.defaultManager attributesOfItemAtPath:file error:nil] fileSize];
    if (size && size < 128 * 1024 * 1024) {
        desc.url = d->archiveURL;
        previous = [d->metal newBinaryArchiveWithDescriptor:desc error:nil];
    }
    d->archiveSources = previous ? @[ d->archive, previous ] : @[ d->archive ];
}

uint64_t sgl_host_gpu_open_headless(void) {
    return sgl_host_gpu_open_metal_layer(NULL);
}
uint64_t sgl_host_gpu_open_xlib(void *d, uint64_t w) { (void)d; (void)w; return 0; }
uint64_t sgl_host_gpu_open_wayland(void *d, void *s) { (void)d; (void)s; return 0; }
uint64_t sgl_host_gpu_open_win32(void *h, void *w) { (void)h; (void)w; return 0; }

uint64_t sgl_host_gpu_open_metal_layer(void *layer) {
    @autoreleasepool {
        SglDevice *d = [SglDevice new];
        d->metal = MTLCreateSystemDefaultDevice();
        if (![d->metal supportsFamily:MTLGPUFamilyApple7])
            return 0;
        d->libraries = [NSMutableDictionary new];
        d->runtimeLibraries = [NSCache new];
        d->runtimeLibraries.countLimit = 64;
        SglQueue *q = [SglQueue new];
        q->device = d;
        q->metal = [d->metal newCommandQueue];
        if (!q->metal)
            return 0;
        q->pages = [NSMutableArray new];
        SglHost *host = [SglHost new];
        host->device = d;
        host->queue = q;
        host->layer = (__bridge CAMetalLayer *)layer;
        if ([d->metal supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) {
            for (id<MTLCounterSet> set in d->metal.counterSets) {
                if ([set.name isEqualToString:MTLCommonCounterSetTimestamp])
                    host->timestamps = set;
            }
        }
        openArchive(d);
        return owned(host);
    }
}

void sgl_host_gpu_close(uint64_t h) {
    if (!h)
        return;
    @autoreleasepool {
        SglHost *host = CFBridgingRelease((void *)h);
        sgl_host_surface_end_frame(h, 0, NULL, NULL, NULL);
        sgl_host_gpu_poll(h, 1);
        sgl_host_capture_stop(h);
        SglDevice *d = host->device;
        if (d->archive && d->archiveDirty) {
            NSError *error = nil;
            NSURL *dir = d->archiveURL.URLByDeletingLastPathComponent;
            NSString *tmpName = [NSString stringWithFormat:@".%@.tmp.%d.%lu",
                                                           d->archiveURL.lastPathComponent, (int)getpid(),
                                                           (unsigned long)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)];
            NSURL *tmpURL = [dir URLByAppendingPathComponent:tmpName];
            if (![[NSFileManager defaultManager] createDirectoryAtURL:dir
                                          withIntermediateDirectories:YES
                                                           attributes:nil
                                                                error:&error] ||
                ![d->archive serializeToURL:tmpURL error:&error]) {
                NSLog(@"sgl.metal archive: %@", error);
                unlink(tmpURL.fileSystemRepresentation);
            } else if (rename(tmpURL.fileSystemRepresentation, d->archiveURL.fileSystemRepresentation) != 0) {
                NSLog(@"sgl.metal archive rename failed");
                unlink(tmpURL.fileSystemRepresentation);
            }
        }
    }
}

uint64_t sgl_host_gpu_device(uint64_t h) {
    return h ? borrowed(HOST(h)->device) : 0;
}

uint64_t sgl_host_gpu_queue(uint64_t h) {
    return h ? borrowed(HOST(h)->queue) : 0;
}

int32_t sgl_host_gpu_error(uint64_t h) {
    return !h || atomic_load(&HOST(h)->device->failed);
}

void sgl_host_gpu_clear_error(uint64_t h) {
    if (h)
        atomic_store(&HOST(h)->device->failed, false);
}

int32_t sgl_host_gpu_has_timestamps(uint64_t h) {
    return h && HOST(h)->timestamps != nil;
}

float sgl_host_gpu_timestamp_period(uint64_t h) {
    // Metal 3 resolved timestamp counters on Apple GPUs are in nanoseconds.
    return h ? 1.0f : 0;
}

uint32_t sgl_host_gpu_max_texture_2d(uint64_t h) {
    return (uint32_t)sgl_limit(sgl_host_gpu_device(h), 0);
}

uint64_t sgl_host_now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
}

void sgl_host_capture_start(uint64_t h) {
    if (!h || HOST(h)->capturing)
        return;
    MTLCaptureDescriptor *desc = [MTLCaptureDescriptor new];
    desc.captureObject = HOST(h)->device->metal;
    NSError *err = nil;
    HOST(h)->capturing = [[MTLCaptureManager sharedCaptureManager] startCaptureWithDescriptor:desc error:&err];
    if (!HOST(h)->capturing)
        NSLog(@"sgl.metal capture: %@", err);
}

void sgl_host_capture_stop(uint64_t h) {
    if (h && HOST(h)->capturing) {
        [[MTLCaptureManager sharedCaptureManager] stopCapture];
        HOST(h)->capturing = false;
    }
}

void sgl_metal_commit(SglQueue *q, id<MTLCommandBuffer> cmd) {
    SglDevice *d = q->device;
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status == MTLCommandBufferStatusError)
            fail(d, done.error.localizedDescription);
    }];
    q->last = cmd;
    [cmd commit];
}

void sgl_host_gpu_poll(uint64_t h, int32_t wait) {
    @autoreleasepool {
        if (!h || !wait)
            return; // Completion handlers run independently of polling.
        SglQueue *q = HOST(h)->queue;
        sgl_metal_flush_uploads(q);
        [q->last waitUntilCompleted];
        sgl_metal_reclaim_uploads(q);
    }
}

uint64_t sgl_host_encoder_new(uint64_t h) {
    if (sgl_host_gpu_error(h))
        return 0;
    @autoreleasepool {
        SglEncoder *enc = [SglEncoder new];
        enc->device = HOST(h)->device;
        enc->command = [HOST(h)->queue->metal commandBuffer];
        if (!enc->command)
            return fail(enc->device, @"command buffer allocation failed");
        return owned(enc);
    }
}

void sgl_host_encoder_drop(uint64_t encoder) {
    @autoreleasepool {
        SglEncoder *enc = CFBridgingRelease((void *)encoder);
        if (enc) {
            sgl_metal_end_blit(enc);
            sgl_metal_settle_builds(enc, false);
        }
    }
}

static uint32_t track(SglQueue *q, id<MTLCommandBuffer> command) {
    unsigned count = atomic_fetch_add(&q->inFlight, 1) + 1;
    [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
        (void)done;
        atomic_fetch_sub(&q->inFlight, 1);
    }];
    return count;
}

static int32_t submit(uint64_t h, uint64_t encoder, id<CAMetalDrawable> drawable, bool tracked) {
    @autoreleasepool {
        SglEncoder *enc = CFBridgingRelease((void *)encoder);
        if (!enc)
            return 0;
        sgl_metal_end_blit(enc);
        if (sgl_host_gpu_error(h) || !sgl_metal_tlas_reads_valid(enc)) {
            if (!sgl_host_gpu_error(h))
                fail(enc->device, @"stale TLAS residency across encoders");
            sgl_metal_settle_builds(enc, false);
            return 0;
        }
        SglQueue *q = HOST(h)->queue;
        // Queue writes survive dropped encoders. Neither buffer is enqueued
        // early, so committing uploads first also covers writes during recording.
        sgl_metal_flush_uploads(q);
        if (drawable)
            [enc->command presentDrawable:drawable];
        if (tracked)
            track(q, enc->command);
        // Sampler IDs are not MTLResources. Retain all referenced tables
        // through completion, without capturing the encoder or its command.
        NSSet *samplers = enc->samplerTables;
        if (samplers) {
            [enc->command addCompletedHandler:^(id<MTLCommandBuffer> done) {
                (void)done;
                (void)samplers;
            }];
        }
        sgl_metal_commit(q, enc->command);
        sgl_metal_settle_builds(enc, true);
        return 1;
    }
}

int32_t sgl_host_encoder_submit(uint64_t h, uint64_t encoder) {
    return submit(h, encoder, nil, false);
}

int32_t sgl_host_encoder_submit_tracked(uint64_t h, uint64_t encoder) {
    return submit(h, encoder, nil, true);
}

uint32_t sgl_host_queue_track(uint64_t h) {
    if (!h)
        return 0;
    @autoreleasepool {
        // A completion handler cannot be attached to an already committed buffer.
        SglQueue *q = HOST(h)->queue;
        id<MTLCommandBuffer> marker = [q->metal commandBuffer];
        if (!marker)
            return fail(q->device, @"queue marker allocation failed");
        unsigned count = track(q, marker);
        sgl_metal_commit(q, marker);
        return count;
    }
}

uint32_t sgl_host_queue_in_flight(uint64_t h) {
    return h ? atomic_load(&HOST(h)->queue->inFlight) : 0;
}

int32_t sgl_host_read_buffer(uint64_t h, uint64_t buffer, uint64_t size, uint8_t *dst, size_t length) {
    SglBuffer src = SGL_OBJECT(SglBuffer, buffer);
    if (!h || !dst || !size || size > length || size > src.length)
        return 0;
    if (src.storageMode == MTLStorageModePrivate) {
        SglBuffer tmp = [src.device newBufferWithLength:size options:MTLResourceStorageModeShared];
        if (!tmp)
            return fail(HOST(h)->device, @"readback allocation failed");
        uint64_t enc = sgl_host_encoder_new(h);
        sgl_copy_buffer(enc, buffer, 0, borrowed(tmp), 0, size);
        if (!sgl_host_encoder_submit(h, enc))
            return 0;
        src = tmp;
    }
    sgl_host_gpu_poll(h, 1);
    if (sgl_host_gpu_error(h))
        return 0;
    memcpy(dst, src.contents, size);
    return 1;
}

int32_t sgl_host_timing_init(uint64_t h, uint32_t capacity) {
    if (!capacity || !sgl_host_gpu_has_timestamps(h))
        return 0;
    SglHost *host = HOST(h);
    MTLCounterSampleBufferDescriptor *desc = [MTLCounterSampleBufferDescriptor new];
    desc.counterSet = host->timestamps;
    desc.sampleCount = capacity;
    desc.storageMode = MTLStorageModeShared;
    host->busy = host->first = host->capacity = 0;
    for (unsigned i = 0; i < SGL_HOST_TIMING_SLOTS; i++) {
        NSError *err = nil;
        SglTiming *slot = &host->ring[i];
        slot->submitted = nil;
        slot->written = [NSMutableData dataWithLength:((size_t)capacity + 7) / 8];
        slot->samples = [host->device->metal newCounterSampleBufferWithDescriptor:desc error:&err];
        if (!slot->samples)
            return fail(host->device, err.localizedDescription);
    }
    host->capacity = capacity;
    return 1;
}

int32_t sgl_host_timing_poll(uint64_t h) {
    return !sgl_host_gpu_error(h);
}

int32_t sgl_host_timing_wait(uint64_t h) {
    @autoreleasepool {
        SglHost *host = HOST(h);
        if (sgl_host_gpu_error(h) || !host->busy)
            return 0;
        id<MTLCommandBuffer> command = host->ring[host->first].submitted;
        [command waitUntilCompleted];
        sgl_metal_reclaim_uploads(host->queue);
        return command.status == MTLCommandBufferStatusCompleted && !sgl_host_gpu_error(h);
    }
}

uint64_t sgl_host_timing_acquire(uint64_t h, uint32_t *out) {
    SglHost *host = HOST(h);
    if (!host || !host->capacity || host->busy == SGL_HOST_TIMING_SLOTS)
        return 0;
    uint32_t i = (host->first + host->busy) % SGL_HOST_TIMING_SLOTS;
    if (out)
        *out = i;
    SglTiming *slot = &host->ring[i];
    memset(slot->written.mutableBytes, 0, slot->written.length);
    return (uintptr_t)slot;
}

void sgl_host_timing_mark_submitted(uint64_t h, uint32_t i, uint32_t count) {
    SglHost *host = HOST(h);
    if (!host || host->busy == SGL_HOST_TIMING_SLOTS ||
        i != (host->first + host->busy) % SGL_HOST_TIMING_SLOTS ||
        !count || count > host->capacity || !host->queue->last)
        return;
    host->ring[i].submitted = host->queue->last;
    host->ring[i].count = count;
    host->busy++;
}

uint32_t sgl_host_timing_read(uint64_t h, uint32_t *out, uint64_t *ticks, size_t maxTicks) {
    SglHost *host = HOST(h);
    if (!host || !host->busy)
        return 0;
    SglTiming *slot = &host->ring[host->first];
    MTLCommandBufferStatus status = slot->submitted.status;
    if (status != MTLCommandBufferStatusCompleted && status != MTLCommandBufferStatusError)
        return 0;
    uint32_t index = host->first;
    host->busy--;
    host->first = (index + 1) % SGL_HOST_TIMING_SLOTS;
    slot->submitted = nil;
    if (status == MTLCommandBufferStatusError)
        return 0; // The completion handler reports command errors.
    @autoreleasepool {
        uint32_t n = slot->count;
        NSData *data = [slot->samples resolveCounterRange:NSMakeRange(0, n)];
        if (data.length != n * sizeof(MTLCounterResultTimestamp))
            return fail(host->device, @"could not resolve timestamp samples");
        const MTLCounterResultTimestamp *samples = data.bytes;
        if (out)
            *out = index;
        if (!ticks || maxTicks < n)
            return 0;
        const uint8_t *written = slot->written.bytes;
        for (uint32_t i = 0; i < n; i++) {
            bool valid = (written[i / 8] & (1u << (i % 8))) && samples[i].timestamp != MTLCounterErrorValue;
            ticks[i] = valid ? samples[i].timestamp : 0;
        }
        return n;
    }
}

uint32_t sgl_host_timing_busy(uint64_t h) {
    return h ? HOST(h)->busy : 0;
}

int32_t sgl_host_surface_configure(uint64_t h, uint32_t w, uint32_t height, uint32_t fmt) {
    SglHost *host = HOST(h);
    uint32_t limit = sgl_host_gpu_max_texture_2d(h);
    if (!host || !host->layer || !w || !height || w > limit || height > limit ||
        (fmt != 3 && fmt != 4 && fmt != 5 && fmt != 19))
        return 0;
    host->layer.device = host->device->metal;
    host->layer.pixelFormat = sgl_metal_format(fmt);
    host->layer.drawableSize = CGSizeMake(w, height);
    host->layer.displaySyncEnabled = YES;
    host->layer.maximumDrawableCount = 3;
    host->configured = !sgl_host_gpu_error(h);
    return host->configured;
}

int32_t sgl_host_surface_recreate_metal(uint64_t h, void *layer) {
    if (!h)
        return 0;
    sgl_host_surface_end_frame(h, 0, NULL, NULL, NULL);
    HOST(h)->configured = false;
    HOST(h)->layer = (__bridge CAMetalLayer *)layer;
    return layer != NULL;
}
int32_t sgl_host_surface_recreate_xlib(uint64_t h, void *d, uint64_t w) { (void)h; (void)d; (void)w; return 0; }
int32_t sgl_host_surface_recreate_wayland(uint64_t h, void *d, void *s) { (void)h; (void)d; (void)s; return 0; }
int32_t sgl_host_surface_recreate_win32(uint64_t h, void *i, void *w) { (void)h; (void)i; (void)w; return 0; }

int32_t sgl_host_surface_begin_frame(uint64_t h, uint64_t *encoder, uint64_t *view) {
    SglHost *host = HOST(h);
    if (sgl_host_gpu_error(h) || !host->configured || host->frame)
        return -1;
    @autoreleasepool {
        host->drawable = [host->layer nextDrawable];
        if (!host->drawable)
            return 0;
        host->frame = sgl_host_encoder_new(h);
        if (!host->frame) {
            host->drawable = nil;
            return -1;
        }
        if (encoder)
            *encoder = host->frame;
        if (view)
            *view = borrowed(host->drawable.texture);
        return 1;
    }
}

void sgl_host_surface_end_frame(uint64_t h, int32_t present, uint32_t *submitted, uint32_t *presented,
                                uint32_t *ok) {
    SglHost *host = HOST(h);
    bool sent = false;
    if (host && host->frame) {
        if (present)
            sent = submit(h, host->frame, host->drawable, false);
        else
            sgl_host_encoder_drop(host->frame);
        host->frame = 0;
        host->drawable = nil;
    }
    if (submitted)
        *submitted = sent;
    if (presented)
        *presented = sent;
    if (ok)
        *ok = !sgl_host_gpu_error(h) && (!present || sent);
}
