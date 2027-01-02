// SPDX-License-Identifier: MIT OR Apache-2.0
#import "metal_internal.h"
#import <MetalFX/MetalFX.h>

enum { MapSamplers = 18, MaxPrimitives = 1 << 24, MaxGeometries = 4096, MaxInstances = 1 << 24 };

uint64_t sgl_metal_rt_limits(SglDevice *device, uint32_t which) {
    if (which == 17)
        return device->metal.argumentBuffersSupport >= MTLArgumentBuffersTier2 ? (4096 - MapSamplers) / 2 : 0;
    if (which == 27)
        return [MTLFXTemporalScalerDescriptor supportsDevice:device->metal];
    const char *disabled = getenv("SGL_DISABLE_HW_RT");
    if (!device->metal.supportsRaytracing || (disabled && !strcmp(disabled, "1")))
        return 0;
    switch (which) {
        case 18:
        case 23: return 1;
        case 19: return MaxPrimitives;
        case 20: return MaxGeometries;
        case 21: return MaxInstances;
        case 22: return 16;
        default: return 0;
    }
}

// On Metal 3 tier 2 each element is one GPU resource ID. Keep the objects
// alive independently of the IDs and prepare the residency list just once.
@interface SglMapTable : NSObject {
  @public
    SglBuffer arguments;
    NSArray *owners;
    id<MTLResource> __unsafe_unretained *textures;
}
@end
@implementation SglMapTable
- (void)dealloc {
    free(textures);
}
@end

uint64_t sgl_layout_ray_maps(uint64_t device, uint32_t slots) {
    if (!slots || slots > sgl_limit(device, 17))
        return 0;
    SglLayout *layout = [SglLayout new];
    layout->count = 2;
    layout->entries[0] = (SglEntry){0, 0, slots * 2, 4, 5, 5, UINT8_MAX};
    layout->entries[1] = (SglEntry){1, 0, MapSamplers, 4, 3, 6, UINT8_MAX};
    return owned(layout);
}

uint64_t sgl_group_ray_maps(uint64_t device, uint64_t layout, const uint64_t *views, size_t views_len,
                            const uint64_t *samplers, size_t samplers_len) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    SglLayout *l = SGL_OBJECT(SglLayout *, layout);
    if (!d || !l || !views || !samplers || l->entries[0].resourceKind != 5 ||
        l->entries[0].arrayCount != views_len || samplers_len != MapSamplers)
        return 0;
    SglGroup *group = [SglGroup new];
    group->layout = l;
    for (unsigned i = 0; i < 2; i++) {
        const uint64_t *handles = i ? samplers : views;
        size_t count = l->entries[i].arrayCount;
        SglMapTable *table = [SglMapTable new];
        table->arguments = [d->metal newBufferWithLength:count * sizeof(MTLResourceID)
                                                 options:MTLResourceStorageModeShared];
        if (!table->arguments)
            return 0;
        if (!i) {
            table->textures = (id<MTLResource> __unsafe_unretained *)calloc(count, sizeof(*table->textures));
            if (!table->textures)
                return 0;
        }
        NSMutableArray *owners = [[NSMutableArray alloc] initWithCapacity:count];
        MTLResourceID *ids = table->arguments.contents;
        for (size_t j = 0; j < count; j++) {
            if (!handles[j])
                return 0;
            [owners addObject:SGL_OBJECT(id, handles[j])];
            if (i) {
                ids[j] = SGL_OBJECT(SglSampler, handles[j]).gpuResourceID;
            } else {
                SglTexture texture = SGL_OBJECT(SglTexture, handles[j]);
                table->textures[j] = texture;
                ids[j] = texture.gpuResourceID;
            }
        }
        table->owners = owners;
        group->bindings[i].object = table;
    }
    return owned(group);
}

typedef id<MTLAccelerationStructure> Accel;
typedef MTLAccelerationStructureUserIDInstanceDescriptor Instance;
typedef MTLAccelerationStructureTriangleGeometryDescriptor Triangle;

@interface SglBlas : NSObject {
  @public
    Accel accel;
    NSUInteger scratchBytes;
    MTLPrimitiveAccelerationStructureDescriptor *desc;
    SglBuffer sizeBuffer;
    id<MTLCommandBuffer> command;
    atomic_uint compactState;
    bool completedSuccessfully; // prepare_compact may follow command completion.
    uint32_t instanceIndex;
}
@end
@implementation SglBlas
@end

// Recording borrows pages from the TLAS pool. Each page owns the exact
// BLAS set for its instance descriptors, including during same-frame queries.
@class SglTlas;
@interface SglInstancePage : NSObject {
  @public
    SglBuffer buffer;
    id<MTLCommandBuffer> owner;
    NSMutableArray<Accel> *children;
    id<MTLResource> __unsafe_unretained *blasPtrs;
    SglTlas *target; // Only while detached from its pool.
    SglInstancePage *next;
}
@end
@implementation SglInstancePage
- (void)dealloc {
    free(blasPtrs);
}
@end

@interface SglTlas : NSObject {
  @public
    Accel accel;
    NSUInteger scratchBytes;
    MTLInstanceAccelerationStructureDescriptor *desc;
    NSMutableArray<SglInstancePage *> *pages;
    SglInstancePage *submitted;
    uint64_t generation;
    uint32_t capacity;
}
@end
@implementation SglTlas
@end

@interface SglTlasRead : NSObject {
  @public
    SglTlas *tlas;
    uint64_t expectedGeneration;
    SglTlasRead *next;
}
@end
@implementation SglTlasRead
@end

bool sgl_metal_tlas_reads_valid(SglEncoder *e) {
    for (SglTlasRead *r = e->tlasReads; r; r = r->next) {
        if (r->tlas->generation != r->expectedGeneration)
            return false;
    }
    return true;
}

void sgl_metal_settle_builds(SglEncoder *e, bool submitted) {
    e->tlasReads = nil;
    // Apply in encoding order so the final build wins. Metal's retained
    // command buffers keep resources from earlier builds/useResources alive.
    while (e->pendingBuilds) {
        SglInstancePage *page = e->pendingBuilds;
        e->pendingBuilds = page->next;
        SglTlas *t = page->target;
        page->next = nil;
        page->target = nil;
        if (submitted) {
            page->owner = e->command;
            t->submitted = page;
            t->generation++;
        } else {
            [page->children removeAllObjects];
        }
        [t->pages addObject:page];
    }
}

void sgl_metal_bind_accel_resources(SglEncoder *e, uint32_t stage, SglSlot slot, id object) {
    id<MTLComputeCommandEncoder> compute = e->compute.metal;
    if (slot.kind != 4) {
        SglMapTable *table = object;
        [compute setBuffer:table->arguments offset:0 atIndex:slot.index];
        // MTLResourceUsageRead replaces deprecated MTLResourceUsageSample on macOS 13+.
        if (table->textures) {
            if (e->compute.usedTextureTable != table) {
                [compute useResources:table->textures count:table->owners.count usage:MTLResourceUsageRead];
                e->compute.usedTextureTable = table;
            }
        } else {
            if (!e->samplerTables)
                e->samplerTables = [NSMutableSet new];
            [e->samplerTables addObject:table];
        }
        return;
    }
    SglTlas *t = object;
    SglInstancePage *page = t->submitted;
    bool localBuild = false;
    for (SglInstancePage *p = e->pendingBuilds; p; p = p->next) {
        if (p->target == t) {
            page = p;
            localBuild = true;
        }
    }
    if (!localBuild) {
        bool tracked = false;
        for (SglTlasRead *r = e->tlasReads; r; r = r->next) {
            if (r->tlas == t) {
                tracked = true;
                break;
            }
        }
        if (!tracked) {
            SglTlasRead *r = [SglTlasRead new];
            r->tlas = t;
            r->expectedGeneration = t->generation;
            r->next = e->tlasReads;
            e->tlasReads = r;
        }
    }
    NSUInteger n = page ? page->children.count : 0;
    if (stage == 4) {
        [compute setAccelerationStructure:t->accel atBufferIndex:slot.index];
        if (n && e->compute.usedTlas != page) {
            [compute useResources:page->blasPtrs count:n usage:MTLResourceUsageRead];
            e->compute.usedTlas = page;
        }
    } else {
        id<MTLRenderCommandEncoder> render = e->render.metal;
        if (stage == 1) {
            [render setVertexAccelerationStructure:t->accel atBufferIndex:slot.index];
            if (n && e->render.usedTlasVertex != page) {
                [render useResources:page->blasPtrs count:n usage:MTLResourceUsageRead
                              stages:MTLRenderStageVertex];
                e->render.usedTlasVertex = page;
            }
        } else {
            [render setFragmentAccelerationStructure:t->accel atBufferIndex:slot.index];
            if (n && e->render.usedTlasFragment != page) {
                [render useResources:page->blasPtrs count:n usage:MTLResourceUsageRead
                              stages:MTLRenderStageFragment];
                e->render.usedTlasFragment = page;
            }
        }
    }
}

static MTLAccelerationStructureUsage usage(uint32_t flags) {
    MTLAccelerationStructureUsage value = MTLAccelerationStructureUsageNone;
    // Flag 0x8 requests ray-hit vertex return, unsupported by this adapter.
    if (flags & 4)
        value |= MTLAccelerationStructureUsagePreferFastBuild;
#if defined(__MAC_26_0)
    else if (flags & 2) {
        if (@available(macOS 26.0, *))
            value |= MTLAccelerationStructureUsagePreferFastIntersection;
    }
#endif
    return value;
}

// Guarantee room for each individual build at creation so allocation
// failure can still select the portable path. Batches can grow this arena.
static bool ensureScratch(SglDevice *d, NSUInteger bytes) {
    if (d->accelScratch.length >= bytes)
        return true;
    SglBuffer scratch = [d->metal newBufferWithLength:bytes options:MTLResourceStorageModePrivate];
    if (!scratch)
        return false;
    d->accelScratch = scratch;
    return true;
}

static Accel allocateAccel(SglDevice *d, MTLAccelerationStructureDescriptor *desc, NSUInteger *scratchBytes) {
    MTLAccelerationStructureSizes sizes = [d->metal accelerationStructureSizesWithDescriptor:desc];
    if (!sizes.accelerationStructureSize || sizes.buildScratchBufferSize > NSUIntegerMax - 255)
        return nil;
    *scratchBytes = (MAX(1, sizes.buildScratchBufferSize) + 255) & ~(NSUInteger)255;
    if (*scratchBytes > d->metal.maxBufferLength || !ensureScratch(d, *scratchBytes))
        return nil;
    return [d->metal newAccelerationStructureWithSize:sizes.accelerationStructureSize];
}

uint64_t sgl_blas_create(uint64_t device, const uint32_t *geometries, size_t geom_words, uint32_t flags) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    if ((flags & 8) || !geometries || !geom_words || geom_words % 3 || geom_words / 3 > MaxGeometries || !sgl_limit(device, 18))
        return 0;
    SglBlas *b = [SglBlas new];
    b->desc = [MTLPrimitiveAccelerationStructureDescriptor new];
    b->desc.usage = usage(flags);
    NSMutableArray *triangles = [[NSMutableArray alloc] initWithCapacity:geom_words / 3];
    NSUInteger total = 0;
    for (size_t i = 0; i < geom_words; i += 3) {
        uint32_t vertices = geometries[i], indices = geometries[i + 1];
        NSUInteger count = (indices ? indices : vertices) / 3;
        total += count;
        if (!vertices || !count || total > MaxPrimitives)
            return 0;
        Triangle *g = [Triangle new];
        g.vertexFormat = MTLAttributeFormatFloat3;
        g.vertexStride = 12;
        if (indices)
            g.indexType = MTLIndexTypeUInt32;
        g.triangleCount = count;
        g.opaque = geometries[i + 2] != 0;
        [triangles addObject:g];
    }
    b->desc.geometryDescriptors = triangles;
    b->accel = allocateAccel(d, b->desc, &b->scratchBytes);
    if (!b->accel)
        return 0;
    if (flags & 1) {
        b->sizeBuffer = [d->metal newBufferWithLength:sizeof(uint32_t) options:MTLResourceStorageModeShared];
        if (!b->sizeBuffer)
            return 0;
    }
    return owned(b);
}

enum { Idle, Pending, Ready, Failed };

// Metal requires the handler before commit. prepare_compact can be called
// either side of completion. Serialize the handoff, including a retried build.
static void trackCompact(SglBlas *b, id<MTLCommandBuffer> command) {
    @synchronized (b) {
        b->completedSuccessfully = false;
        b->command = command;
        atomic_store(&b->compactState, Idle);
    }
    __weak SglBlas *weakBlas = b;
    [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
        SglBlas *blas = weakBlas;
        if (!blas)
            return;
        @synchronized (blas) {
            if (blas->command == done) {
                blas->completedSuccessfully = done.status == MTLCommandBufferStatusCompleted;
                if (atomic_load(&blas->compactState) == Pending)
                    atomic_store(&blas->compactState, blas->completedSuccessfully ? Ready : Failed);
                blas->command = nil;
            }
        }
    }];
}

void sgl_blas_prepare_compact(uint64_t blas) {
    SglBlas *b = SGL_OBJECT(SglBlas *, blas);
    if (!b)
        return;
    @synchronized (b) {
        if (atomic_load(&b->compactState) != Idle)
            return;
        atomic_store(&b->compactState, b->command ? Pending : b->completedSuccessfully ? Ready : Failed);
    }
}

uint32_t sgl_blas_compact_status(uint64_t blas) {
    return blas ? atomic_load(&SGL_OBJECT(SglBlas *, blas)->compactState) : Failed;
}

uint64_t sgl_blas_compact(uint64_t queue, uint64_t blas) {
    @autoreleasepool {
        SglQueue *q = SGL_OBJECT(SglQueue *, queue);
        SglBlas *src = SGL_OBJECT(SglBlas *, blas);
        if (!q || sgl_blas_compact_status(blas) != Ready || !src->sizeBuffer)
            return 0;
        uint32_t bytes = *(const uint32_t *)src->sizeBuffer.contents;
        if (!bytes)
            return 0;
        SglBlas *dst = [SglBlas new];
        dst->accel = [q->device->metal newAccelerationStructureWithSize:bytes];
        if (!dst->accel)
            return 0;
        // Share queued uploads when a frame is already being prepared.
        // Taking another queue slot here can block a moving camera until
        // an entire previous frame completes. The upload batch survives a
        // dropped camera and flushes before submission or a blocking poll.
        bool batched = q->uploads != nil;
        id<MTLCommandBuffer> command = batched ? q->uploads : [q->metal commandBuffer];
        if (batched) {
            [q->blit endEncoding];
            q->blit = nil;
        }
        id<MTLAccelerationStructureCommandEncoder> enc = [command accelerationStructureCommandEncoder];
        if (!enc)
            return 0;
        [enc copyAndCompactAccelerationStructure:src->accel toAccelerationStructure:dst->accel];
        [enc endEncoding];
        trackCompact(dst, command);
        if (!batched)
            sgl_metal_commit(q, command);
        return owned(dst);
    }
}

static SglInstancePage *newPage(SglTlas *t) {
    SglInstancePage *page = [SglInstancePage new];
    page->buffer = [t->accel.device newBufferWithLength:MAX(1u, t->capacity) * sizeof(Instance)
                                                options:MTLResourceStorageModeShared];
    if (!page->buffer)
        return nil;
    page->children = [[NSMutableArray alloc] initWithCapacity:t->capacity];
    page->blasPtrs = (id<MTLResource> __unsafe_unretained *)calloc(MAX(1u, t->capacity), sizeof(*page->blasPtrs));
    return page->blasPtrs ? page : nil;
}

uint64_t sgl_tlas_create(uint64_t device, uint32_t max_instances, uint32_t flags) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    if ((flags & 8) || max_instances > MaxInstances || !sgl_limit(device, 18))
        return 0;
    SglTlas *t = [SglTlas new];
    t->capacity = max_instances;
    t->desc = [MTLInstanceAccelerationStructureDescriptor new];
    t->desc.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeUserID;
    t->desc.instanceDescriptorStride = sizeof(Instance);
    t->desc.instanceCount = max_instances;
    t->desc.usage = usage(flags);
    t->accel = allocateAccel(d, t->desc, &t->scratchBytes);
    if (!t->accel)
        return 0;
    t->pages = [NSMutableArray new];
    for (unsigned i = 0; i < 4; i++) {
        SglInstancePage *page = newPage(t);
        if (!page)
            return 0;
        [t->pages addObject:page];
    }
    return owned(t);
}

static bool instances(SglTlas *t, SglEncoder *e, const uint64_t *handles, size_t count,
                      const uint32_t *meta, const float *rows) {
    SglInstancePage *page = nil;
    for (SglInstancePage *candidate in t->pages) {
        if (candidate != t->submitted &&
            (!candidate->owner || candidate->owner.status >= MTLCommandBufferStatusCompleted)) {
            page = candidate;
            break;
        }
    }
    // More outstanding builds than the initial ring, including several
    // builds in one command buffer. Never wait on an uncommitted command.
    if (page)
        [t->pages removeObjectIdenticalTo:page];
    else
        page = newPage(t);
    if (!page)
        return false;
    page->owner = nil;
    page->target = t;
    if (e->lastBuild)
        e->lastBuild->next = page;
    else
        e->pendingBuilds = page;
    e->lastBuild = page;
    t->desc.instanceDescriptorBuffer = page->buffer;
    Instance *dst = page->buffer.contents;
    NSUInteger previous = page->children.count;
    uint32_t unique = 0, n = 0;
    for (size_t i = 0; i < MIN(count, t->capacity); i++) {
        SglBlas *b = SGL_OBJECT(SglBlas *, handles[i]);
        if (!b)
            continue;
        // The index is only a hint. Validate against this build's prefix so
        // reordered instances and sharing a BLAS between TLASes are safe.
        if (b->instanceIndex >= unique || page->blasPtrs[b->instanceIndex] != b->accel) {
            b->instanceIndex = unique;
            if (unique >= previous || page->blasPtrs[unique] != b->accel) {
                page->children[unique] = b->accel;
                page->blasPtrs[unique] = b->accel;
            }
            unique++;
        }
        Instance *item = &dst[n++];
        item->accelerationStructureIndex = b->instanceIndex;
        item->options = MTLAccelerationStructureInstanceOptionNone;
        item->mask = meta[2 * i + 1] & 0xff;
        item->intersectionFunctionTableOffset = 0;
        item->userID = meta[2 * i] & 0xffffff;
        const float *m = rows + 12 * i;
        for (unsigned j = 0; j < 4; j++)
            item->transformationMatrix.columns[j] = MTLPackedFloat3Make(m[j], m[j + 4], m[j + 8]);
    }
    if (unique < previous)
        [page->children removeObjectsInRange:NSMakeRange(unique, previous - unique)];
    t->desc.instanceCount = n;
    return true;
}

static bool validGeometry(SglBlas *b, size_t count, const uint64_t *words) {
    NSArray *geometries = b->desc.geometryDescriptors;
    if (!b->desc || !count || count != geometries.count)
        return false;
    for (size_t i = 0; i < count; i++, words += 8) {
        Triangle *g = geometries[i];
        SglBuffer vertices = SGL_OBJECT(SglBuffer, words[0]);
        SglBuffer indices = SGL_OBJECT(SglBuffer, words[4]);
        uint64_t stride = words[1], first = words[2], vc = words[3], start = words[5], ic = words[6];
        // Only the position of the last vertex is read, not its trailing padding.
        if (stride < 12 || stride % 4 || !vc || vertices.length < 12 ||
            first > (vertices.length - 12) / stride || vc - 1 > (vertices.length - 12) / stride - first ||
            (ic ? ic : vc) / 3 != g.triangleCount)
            return false;
        if (ic && (start >= indices.length / 4 || ic > indices.length / 4 - start))
            return false;
    }
    return true;
}

// Attach buffers only after validation and all fallible setup have succeeded.
static void bindGeometry(SglBlas *b, const uint64_t *words) {
    for (Triangle *g in b->desc.geometryDescriptors) {
        g.vertexBuffer = SGL_OBJECT(SglBuffer, words[0]);
        g.vertexBufferOffset = words[2] * words[1];
        g.vertexStride = words[1];
        g.indexBuffer = words[6] ? SGL_OBJECT(SglBuffer, words[4]) : nil;
        g.indexBufferOffset = words[6] ? words[5] * 4 : 0;
        g.opaque = words[7] != 0;
        words += 8;
    }
}

void sgl_build_accel(uint64_t encoder, const uint64_t *blas_handles, size_t blas_count,
                     const uint32_t *blas_geom_counts, size_t blas_geom_counts_len,
                     const uint64_t *blas_geom_words, size_t blas_geom_words_len, uint64_t tlas,
                     const uint64_t *tlas_blas, size_t tlas_count, const uint32_t *tlas_meta,
                     size_t tlas_meta_len, const float *tlas_transforms, size_t tlas_transforms_len) {
    @autoreleasepool {
        SglEncoder *e = SGL_OBJECT(SglEncoder *, encoder);
        SglTlas *t = SGL_OBJECT(SglTlas *, tlas);
        if (!e || (!t && !blas_count) || blas_count != blas_geom_counts_len || blas_geom_words_len % 8 ||
            (blas_count && (!blas_handles || !blas_geom_counts || !blas_geom_words)) ||
            (t && (tlas_count > SIZE_MAX / 12 || tlas_meta_len != 2 * tlas_count ||
                   tlas_transforms_len != 12 * tlas_count ||
                   (tlas_count && (!tlas_blas || !tlas_meta || !tlas_transforms)))))
            return;
        // Bound extra batch storage. Larger individual builds already
        // reserved their own minimum at creation. On pressure or overflow
        // the tracked buffer safely serializes only reused slices.
        NSUInteger limit = MIN(e->device->metal.maxBufferLength, 64u * 1024 * 1024);
        NSUInteger batch = 0;
        size_t cursor = 0;
        for (size_t i = 0; i < blas_count; i++) {
            SglBlas *b = SGL_OBJECT(SglBlas *, blas_handles[i]);
            size_t count = blas_geom_counts[i];
            if (!b || count > (blas_geom_words_len - cursor) / 8 ||
                !validGeometry(b, count, blas_geom_words + cursor))
                return;
            batch += MIN(limit - batch, b->scratchBytes);
            cursor += count * 8;
        }
        ensureScratch(e->device, MAX(batch, t ? t->scratchBytes : 0));
        if (t && !instances(t, e, tlas_blas, tlas_count, tlas_meta, tlas_transforms)) {
            fail(e->device, @"instance buffer allocation failed");
            return;
        }
        sgl_metal_end_blit(e);
        id<MTLAccelerationStructureCommandEncoder> enc = [e->command accelerationStructureCommandEncoder];
        if (!enc) {
            fail(e->device, @"acceleration structure encoder allocation failed");
            return;
        }
        SglBuffer scratch = e->device->accelScratch;
        NSUInteger offset = 0;
        cursor = 0;
        for (size_t i = 0; i < blas_count; i++) {
            SglBlas *b = SGL_OBJECT(SglBlas *, blas_handles[i]);
            if (b->scratchBytes > scratch.length - offset)
                offset = 0;
            bindGeometry(b, blas_geom_words + cursor);
            cursor += blas_geom_counts[i] * 8;
            [enc buildAccelerationStructure:b->accel descriptor:b->desc scratchBuffer:scratch
                         scratchBufferOffset:offset];
            offset += b->scratchBytes;
            for (Triangle *g in b->desc.geometryDescriptors) {
                g.vertexBuffer = nil;
                g.indexBuffer = nil;
            }
            if (b->sizeBuffer) {
                [enc writeCompactedAccelerationStructureSize:b->accel toBuffer:b->sizeBuffer
                                                      offset:0 sizeDataType:MTLDataTypeUInt];
                trackCompact(b, e->command);
            }
        }
        if (t) {
            // The dependent TLAS can reuse the BLAS arena from byte zero.
            t->desc.instancedAccelerationStructures = e->lastBuild->children;
            [enc buildAccelerationStructure:t->accel descriptor:t->desc scratchBuffer:scratch scratchBufferOffset:0];
            t->desc.instancedAccelerationStructures = nil;
        }
        [enc endEncoding];
    }
}

uint64_t sgl_metalfx_create(uint64_t device, uint32_t in_w, uint32_t in_h, uint32_t out_w, uint32_t out_h,
                            uint32_t color_fmt, uint32_t depth_fmt, uint32_t motion_fmt, uint32_t out_fmt) {
    if (!in_w || !in_h || !out_w || !out_h || !sgl_limit(device, 27))
        return 0;
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    MTLFXTemporalScalerDescriptor *desc = [MTLFXTemporalScalerDescriptor new];
    desc.inputWidth = in_w;
    desc.inputHeight = in_h;
    desc.outputWidth = out_w;
    desc.outputHeight = out_h;
    desc.colorTextureFormat = sgl_metal_format(color_fmt);
    desc.depthTextureFormat = sgl_metal_format(depth_fmt);
    desc.motionTextureFormat = sgl_metal_format(motion_fmt);
    desc.outputTextureFormat = sgl_metal_format(out_fmt);
    if (!desc.colorTextureFormat || !desc.depthTextureFormat || !desc.motionTextureFormat || !desc.outputTextureFormat)
        return 0;
    desc.autoExposureEnabled = NO;
    desc.inputContentPropertiesEnabled = NO;
    id<MTLFXTemporalScaler> fx = [desc newTemporalScalerWithDevice:d->metal];
    fx.depthReversed = YES;
    return fx ? owned(fx) : 0;
}

uint32_t sgl_metalfx_encode(uint64_t encoder, uint64_t scaler, uint64_t color_tex, uint64_t depth_tex,
                            uint64_t motion_tex, uint64_t out_tex, float jitter_x, float jitter_y,
                            float motion_scale_x, float motion_scale_y, uint32_t reset) {
    SglEncoder *e = SGL_OBJECT(SglEncoder *, encoder);
    if (!e || !scaler || !color_tex || !depth_tex || !motion_tex || !out_tex)
        return 0;
    sgl_metal_end_blit(e);
    id<MTLFXTemporalScaler> fx = SGL_OBJECT(id<MTLFXTemporalScaler>, scaler);
    fx.colorTexture = SGL_OBJECT(SglTexture, color_tex);
    fx.depthTexture = SGL_OBJECT(SglTexture, depth_tex);
    fx.motionTexture = SGL_OBJECT(SglTexture, motion_tex);
    fx.outputTexture = SGL_OBJECT(SglTexture, out_tex);
    fx.jitterOffsetX = jitter_x;
    fx.jitterOffsetY = jitter_y;
    fx.motionVectorScaleX = motion_scale_x;
    fx.motionVectorScaleY = motion_scale_y;
    fx.reset = reset != 0;
    [fx encodeToCommandBuffer:e->command];
    fx.colorTexture = nil;
    fx.depthTexture = nil;
    fx.motionTexture = nil;
    fx.outputTexture = nil;
    return 1;
}
