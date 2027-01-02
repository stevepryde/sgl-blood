// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <stdatomic.h>
#include "../../pkg/gpu/driver.h"
#include "../../pkg/host/gpu_host.h"
#include "shader_bridge.h"

// Created handles transfer one ARC reference. Host-owned handles and pass
// pointers are borrowed. Metal command buffers retain their encoded resources.
#define SGL_OBJECT(type, h) ((__bridge type)(void *)(uintptr_t)(h))
static inline SglHandle borrowed(id obj) {
    return (uintptr_t)(__bridge void *)obj;
}
static inline SglHandle owned(id obj) {
    return (uintptr_t)CFBridgingRetain(obj);
}
typedef id<MTLBuffer> SglBuffer;
typedef id<MTLTexture> SglTexture;
typedef id<MTLTexture> SglView;
typedef id<MTLSamplerState> SglSampler;
enum { MaxGroups = 4, MaxEntries = 64, MaxSizes = 32, MaxColors = 8 };

@class SglRuntimeLibrary;
@interface SglDevice : NSObject {
  @public
    id<MTLDevice> metal;
    NSMutableDictionary<NSString *, id<MTLLibrary>> *libraries;
    NSCache<NSArray *, SglRuntimeLibrary *> *runtimeLibraries;
    id<MTLBinaryArchive> archive;
    NSArray<id<MTLBinaryArchive>> *archiveSources;
    NSURL *archiveURL;
    bool archiveDirty;
    atomic_bool failed;
    SglBuffer accelScratch; // Tracked arena shared by builds on the host queue.
    id<MTLDepthStencilState> depthStates[64]; // compare (3 bits), write (1), stencil (2)
}
@end
static inline SglHandle fail(SglDevice *device, NSString *reason) {
    if (device)
        atomic_store(&device->failed, true);
    NSLog(@"sgl.metal %@", reason);
    return 0;
}
static inline SglHandle resource(SglDevice *device, id obj, NSString *reason) {
    return obj ? owned(obj) : fail(device, reason);
}

@class SglUploadPage;
@interface SglQueue : NSObject {
  @public
    SglDevice *device;
    id<MTLCommandQueue> metal;
    id<MTLCommandBuffer> last, uploads;
    id<MTLBlitCommandEncoder> blit;
    NSMutableArray<SglUploadPage *> *pages;
    SglUploadPage *current;
    atomic_uint inFlight;
}
@end
typedef struct {
    id<MTLCounterSampleBuffer> samples;
    NSMutableData *written; // One bit per sample, reset on acquisition.
    id<MTLCommandBuffer> submitted;
    uint32_t count;
} SglTiming;
@interface SglHost : NSObject {
  @public
    SglDevice *device; // Single atomic error flag shared by host, queue and device.
    SglQueue *queue;
    id<MTLCounterSet> timestamps;
    SglTiming ring[SGL_HOST_TIMING_SLOTS];
    uint32_t first, busy, capacity;
    CAMetalLayer *layer;
    bool configured, capturing;
    id<CAMetalDrawable> drawable;
    SglHandle frame;
}
@end

typedef enum { MSL, Slang, MetalLibrary } SglLanguage;
@interface SglShader : NSObject {
  @public
    NSData *source;
    SglLanguage language;
    id<MTLLibrary> libraries[2]; // Optional second library for a separate fragment stage.
    NSString *metadata[2], *constants;
}
@end
typedef struct {
    uint32_t binding, format, arrayCount;
    uint8_t visibility, kind, resourceKind, dynamicIndex;
} SglEntry;
@interface SglLayout : NSObject {
  @public
    uint32_t count, dynamics;
    SglEntry entries[MaxEntries]; // sorted by binding, including dynamic uniforms
}
@end
typedef struct {
    id object;
    NSUInteger offset, length;
} SglBinding;
@interface SglGroup : NSObject {
  @public
    SglLayout *layout;
    SglBinding bindings[MaxEntries];
}
@end

typedef struct {
    uint8_t entry, kind, index, dynamicIndex;
} SglSlot;
typedef struct {
    uint8_t groupPlusOne, entry; // zero denotes a hole in the shader's table
} SglSizeRef;
typedef struct {
    uint8_t slot, count, groupMask;
    SglSizeRef refs[MaxEntries];
} SglSizeTable;
typedef struct {
    SglSlot slots[MaxGroups][MaxEntries];
    uint8_t count[MaxGroups];
    SglSizeTable sizes, inputSizes;
} SglPlan;
typedef struct {
    SglLayout *layouts[MaxGroups];
    uint8_t groupCount;
    bool isSlang;
} SglPipelineLayout;
@interface SglRenderPipeline : NSObject {
  @public
    id<MTLRenderPipelineState> state;
    id<MTLDepthStencilState> depth;
    MTLPrimitiveType primitive;
    MTLCullMode cull;
    MTLWinding winding;
    MTLDepthClipMode clip;
    float bias, slope;
    SglPipelineLayout layout;
    SglPlan vertex, fragment;
}
@end
@interface SglComputePipeline : NSObject {
  @public
    id<MTLComputePipelineState> state;
    MTLSize threads;
    SglPipelineLayout layout;
    SglPlan plan;
}
@end

@class SglEncoder, SglInstancePage, SglTlasRead, SglMapTable;
typedef struct {
    __unsafe_unretained SglEncoder *recorder; // pass storage belongs to the encoder
    SglGroup *groups[MaxGroups];
    uint32_t offsets[MaxGroups][MaxEntries];
    uint8_t dirty, sizesDirty; // group bits, stage bits
    bool invalid;
} SglBindings;
typedef struct {
    id<MTLRenderCommandEncoder> metal;
    SglRenderPipeline *pipeline;
    SglBindings bound;
    SglBuffer index;
    NSUInteger offset;
    MTLIndexType type;
    SglInstancePage *usedTlasVertex;
    SglInstancePage *usedTlasFragment;
} SglRenderPass;
typedef struct {
    id<MTLComputeCommandEncoder> metal;
    SglComputePipeline *pipeline;
    SglBindings bound;
    SglInstancePage *usedTlas;
    SglMapTable *usedTextureTable;
} SglComputePass;
@interface SglEncoder : NSObject {
  @public
    SglDevice *device;
    id<MTLCommandBuffer> command;
    id<MTLBlitCommandEncoder> blit;
    // Reuse descriptors and inline pass storage across all passes in this frame.
    MTLRenderPassDescriptor *renderDesc;
    MTLComputePassDescriptor *computeDesc;
    SglInstancePage *pendingBuilds, *lastBuild;
    SglTlasRead *tlasReads;
    NSMutableSet<SglMapTable *> *samplerTables;
    SglRenderPass render;
    SglComputePass compute;
}
@end
void sgl_metal_end_blit(SglEncoder *encoder);
void sgl_metal_reclaim_uploads(SglQueue *queue);
void sgl_metal_flush_uploads(SglQueue *queue);
void sgl_metal_commit(SglQueue *queue, id<MTLCommandBuffer> command);
MTLPixelFormat sgl_metal_format(uint32_t code);
MTLCompareFunction sgl_metal_compare(uint32_t code);

uint64_t sgl_metal_rt_limits(SglDevice *device, uint32_t which);
bool sgl_metal_tlas_reads_valid(SglEncoder *encoder);
void sgl_metal_settle_builds(SglEncoder *encoder, bool submitted);
void sgl_metal_bind_accel_resources(SglEncoder *encoder, uint32_t stage, SglSlot slot, id object);
uint32_t sgl_metal_transfer_format(SglTexture texture);
