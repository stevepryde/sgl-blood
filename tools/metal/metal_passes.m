// SPDX-License-Identifier: MIT OR Apache-2.0
#import "metal_internal.h"

#define RENDER(h) ((SglRenderPass *)(uintptr_t)(h))
#define COMPUTE(h) ((SglComputePass *)(uintptr_t)(h))

void sgl_metal_end_blit(SglEncoder *e) {
    [e->blit endEncoding];
    e->blit = nil;
}

static id<MTLBlitCommandEncoder> blit(uint64_t encoder) {
    SglEncoder *e = SGL_OBJECT(SglEncoder *, encoder);
    if (!e)
        return nil;
    if (!e->blit) {
        @autoreleasepool {
            e->blit = [e->command blitCommandEncoder];
        }
        if (!e->blit)
            fail(e->device, @"blit encoder allocation failed");
    }
    return e->blit;
}

void sgl_copy_buffer(uint64_t enc, uint64_t src, uint64_t from, uint64_t dst, uint64_t to, uint64_t bytes) {
    if (src && dst && bytes)
        [blit(enc) copyFromBuffer:SGL_OBJECT(SglBuffer, src)
                     sourceOffset:from
                         toBuffer:SGL_OBJECT(SglBuffer, dst)
                destinationOffset:to
                             size:bytes];
}

void sgl_clear_buffer(uint64_t enc, uint64_t buffer, uint64_t offset, uint64_t size) {
    SglBuffer b = SGL_OBJECT(SglBuffer, buffer);
    if (offset >= b.length || !size)
        return;
    if (size == UINT64_MAX)
        size = b.length - offset;
    if (size <= b.length - offset)
        [blit(enc) fillBuffer:b range:NSMakeRange(offset, size) value:0];
}

static void copy_texture_at(uint64_t enc, uint64_t src, uint32_t sm, uint32_t sl, uint64_t dst, uint32_t dm,
                      uint32_t dl, uint32_t w, uint32_t h, uint32_t layers,
                      uint32_t sx, uint32_t sy, uint32_t dx, uint32_t dy) {
    if (!w || !h || !layers || !src || !dst)
        return;
    SglTexture a = SGL_OBJECT(SglTexture, src), b = SGL_OBJECT(SglTexture, dst);
    bool av = a.textureType == MTLTextureType3D, bv = b.textureType == MTLTextureType3D;
    id<MTLBlitCommandEncoder> copy = blit(enc);
    for (unsigned i = 0; i < layers; i++) {
        [copy copyFromTexture:a
                  sourceSlice:av ? 0 : sl + i
                  sourceLevel:sm
                 sourceOrigin:MTLOriginMake(sx, sy, av ? sl + i : 0)
                   sourceSize:MTLSizeMake(w, h, 1)
                    toTexture:b
             destinationSlice:bv ? 0 : dl + i
             destinationLevel:dm
            destinationOrigin:MTLOriginMake(dx, dy, bv ? dl + i : 0)];
    }
}

void sgl_copy_texture(uint64_t enc, uint64_t src, uint32_t sm, uint32_t sl, uint64_t dst, uint32_t dm,
                      uint32_t dl, uint32_t w, uint32_t h, uint32_t layers) {
    copy_texture_at(enc, src, sm, sl, dst, dm, dl, w, h, layers, 0, 0, 0, 0);
}

void sgl_copy_texture_region(uint64_t encoder, uint64_t src, uint64_t dst, uint32_t mip, uint32_t sx, uint32_t sy,
                             uint32_t dx, uint32_t dy, uint32_t w, uint32_t h) {
    copy_texture_at(encoder, src, mip, 0, dst, mip, 0, w, h, 1, sx, sy, dx, dy);
}

void sgl_copy_texture_to_buffer(uint64_t enc, uint64_t src, uint32_t mip, uint32_t layer, uint32_t x,
                                uint32_t y, uint32_t w, uint32_t h, uint64_t dst, uint64_t offset,
                                uint32_t pitch, uint32_t rows) {
    if (!w || !h || !src || !dst)
        return;
    SglTexture t = SGL_OBJECT(SglTexture, src);
    uint32_t f = sgl_metal_transfer_format(t);
    if (!f || mip >= t.mipmapLevelCount)
        return;
    bool volume = t.textureType == MTLTextureType3D;
    NSUInteger width = MAX(1, t.width >> mip), height = MAX(1, t.height >> mip);
    NSUInteger block = f >= 24 ? 4 : 1;
    if (x >= width || y >= height || x % block || y % block || w > width - x + block - 1 ||
        h > height - y + block - 1)
        return;
    NSUInteger copyWidth = MIN(w, width - x), copyHeight = MIN(h, height - y);
    NSUInteger imageRows = rows ? rows : (copyHeight + block - 1) / block;
    [blit(enc) copyFromTexture:t
                     sourceSlice:volume ? 0 : layer
                     sourceLevel:mip
                    sourceOrigin:MTLOriginMake(x, y, volume ? layer : 0)
                      sourceSize:MTLSizeMake(copyWidth, copyHeight, 1)
                        toBuffer:SGL_OBJECT(SglBuffer, dst)
               destinationOffset:offset
          destinationBytesPerRow:pitch
        destinationBytesPerImage:volume ? (NSUInteger)pitch * imageRows : 0];
}

static NSUInteger sampleIndex(SglTiming *slot, uint32_t index) {
    if (!slot || index >= slot->samples.sampleCount)
        return MTLCounterDontSample;
    uint8_t *written = slot->written.mutableBytes;
    written[index / 8] |= 1u << (index % 8);
    return index;
}

static void attachment(MTLRenderPassAttachmentDescriptor *desc, SglView texture, const uint32_t *ops,
                       bool readOnly) {
    desc.texture = texture;
    desc.loadAction = readOnly || ops[0] ? MTLLoadActionLoad : MTLLoadActionClear;
    desc.storeAction = readOnly || ops[1] ? MTLStoreActionStore : MTLStoreActionDontCare;
}

uint64_t sgl_begin_render_3d(uint64_t encoder, const uint64_t *views, size_t n, const uint64_t *resolves,
                             size_t rn, const uint32_t *ops, size_t on, const float *clears, size_t cn,
                             uint64_t depth, const uint32_t *z, size_t zn, float depthClear,
                             uint32_t stencilClear, uint64_t query, uint32_t start, uint32_t end) {
    SglEncoder *e = SGL_OBJECT(SglEncoder *, encoder);
    if (!e || n > MaxColors || (n && (!views || !ops || !clears)) || (rn && (!resolves || rn != n)) ||
        on != 2 * n || cn != 4 * n || (depth ? (!z || (zn != 3 && zn != 6)) : zn != 0))
        return 0;
    if (depth && !z[2] && !z[0] && !(depthClear >= 0 && depthClear <= 1))
        return 0;
    for (size_t i = 0; i < on; i++)
        if (ops[i] > 1)
            return 0;
    for (size_t i = 0; i < zn; i++)
        if (z[i] > 1)
            return 0;
    sgl_metal_end_blit(e);
    @autoreleasepool {
        if (!e->renderDesc)
            e->renderDesc = [MTLRenderPassDescriptor new];
        MTLRenderPassDescriptor *desc = e->renderDesc;
        bool attached = depth != 0;
        for (unsigned i = 0; i < MaxColors; i++) {
            MTLRenderPassColorAttachmentDescriptor *a = desc.colorAttachments[i];
            a.resolveTexture = nil;
            if (i >= n || !views[i]) {
                a.texture = nil;
                continue;
            }
            attached = true;
            attachment(a, SGL_OBJECT(SglView, views[i]), ops + 2 * i, false);
            const float *c = clears + 4 * i;
            a.clearColor = MTLClearColorMake(c[0], c[1], c[2], c[3]);
            if (rn && resolves[i]) {
                a.resolveTexture = SGL_OBJECT(SglView, resolves[i]);
                a.storeAction = ops[2 * i + 1] ? MTLStoreActionStoreAndMultisampleResolve
                                               : MTLStoreActionMultisampleResolve;
            }
        }
        if (!attached)
            return 0;
        desc.depthAttachment.texture = nil;
        desc.stencilAttachment.texture = nil;
        if (depth) {
            SglView tex = SGL_OBJECT(SglView, depth);
            if (tex.pixelFormat != MTLPixelFormatStencil8) {
                attachment(desc.depthAttachment, tex, z, z[2]);
                desc.depthAttachment.clearDepth = depthClear;
            }
            if (tex.pixelFormat == MTLPixelFormatStencil8 ||
                tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) {
                const uint32_t *stencil = zn == 3 ? z : z + 3;
                attachment(desc.stencilAttachment, tex, stencil, stencil[2]);
                desc.stencilAttachment.clearStencil = stencilClear;
            }
        }
        MTLRenderPassSampleBufferAttachmentDescriptor *ts = desc.sampleBufferAttachments[0];
        SglTiming *slot = (SglTiming *)(uintptr_t)query;
        ts.sampleBuffer = slot ? slot->samples : nil;
        ts.startOfVertexSampleIndex = sampleIndex(slot, start);
        ts.endOfVertexSampleIndex = ts.startOfFragmentSampleIndex = MTLCounterDontSample;
        ts.endOfFragmentSampleIndex = sampleIndex(slot, end);
        e->render.metal = [e->command renderCommandEncoderWithDescriptor:desc];
        if (!e->render.metal)
            return fail(e->device, @"render pass creation failed");
        e->render.bound.recorder = e;
        return (uintptr_t)&e->render;
    }
}

uint64_t sgl_begin(uint64_t enc, uint64_t color, uint64_t depth, uint64_t resolve, uint32_t load,
                   uint32_t store, uint64_t query, uint32_t start, uint32_t end) {
    uint32_t ops[] = {load, store, 0};
    float clear[4] = {0};
    if (!color)
        return 0;
    return sgl_begin_render_3d(enc, &color, 1, &resolve, 1, ops, 2, clear, 4, depth, ops, depth ? 3 : 0, 1, 0,
                               query, start, end);
}

uint64_t sgl_begin_mrt(uint64_t enc, const uint64_t *views, size_t n, const uint32_t *ops, size_t on,
                       const float *clears, size_t cn, uint64_t depth, uint32_t load, uint32_t store) {
    uint32_t z[] = {load, store, 0};
    if (!n || n > 4)
        return 0;
    return sgl_begin_render_3d(enc, views, n, NULL, 0, ops, on, clears, cn, depth, z, depth ? 3 : 0, 1, 0, 0, 0,
                               0);
}

uint64_t sgl_begin_compute(uint64_t encoder, uint64_t query, uint32_t start, uint32_t end) {
    SglEncoder *e = SGL_OBJECT(SglEncoder *, encoder);
    if (!e)
        return 0;
    sgl_metal_end_blit(e);
    @autoreleasepool {
        if (!e->computeDesc)
            e->computeDesc = [MTLComputePassDescriptor new];
        MTLComputePassSampleBufferAttachmentDescriptor *ts = e->computeDesc.sampleBufferAttachments[0];
        SglTiming *slot = (SglTiming *)(uintptr_t)query;
        ts.sampleBuffer = slot ? slot->samples : nil;
        ts.startOfEncoderSampleIndex = sampleIndex(slot, start);
        ts.endOfEncoderSampleIndex = sampleIndex(slot, end);
        e->compute.metal = [e->command computeCommandEncoderWithDescriptor:e->computeDesc];
        if (!e->compute.metal)
            return fail(e->device, @"compute pass creation failed");
        e->compute.bound.recorder = e;
        return (uintptr_t)&e->compute;
    }
}

void sgl_end(uint64_t h) {
    if (!h)
        return;
    [RENDER(h)->metal endEncoding];
    *RENDER(h) = (SglRenderPass){0};
}

void sgl_end_compute(uint64_t h) {
    if (!h)
        return;
    [COMPUTE(h)->metal endEncoding];
    *COMPUTE(h) = (SglComputePass){0};
}

void sgl_set_viewport(uint64_t h, float x, float y, float w, float height, float min, float max) {
    if (h)
        [RENDER(h)->metal setViewport:(MTLViewport){x, y, w, height, min, max}];
}

void sgl_set_scissor(uint64_t h, uint32_t x, uint32_t y, uint32_t w, uint32_t height) {
    if (h)
        [RENDER(h)->metal setScissorRect:(MTLScissorRect){x, y, w, height}];
}

void sgl_set_stencil_ref(uint64_t h, uint32_t ref) {
    if (h)
        [RENDER(h)->metal setStencilReferenceValue:ref];
}

void sgl_set_blend_constant(uint64_t h, float r, float g, float b, float a) {
    if (h)
        [RENDER(h)->metal setBlendColorRed:r green:g blue:b alpha:a];
}

void sgl_vertex_ex(uint64_t h, uint32_t slot, uint64_t buffer, uint64_t offset, uint64_t size) {
    SglBuffer b = SGL_OBJECT(SglBuffer, buffer);
    if (h && slot < 8 && offset <= b.length && size <= b.length - offset)
        [RENDER(h)->metal setVertexBuffer:b offset:offset atIndex:30 - slot];
}

void sgl_vertex(uint64_t h, uint32_t slot, uint64_t buffer) {
    sgl_vertex_ex(h, slot, buffer, 0, 0);
}

void sgl_index_ex(uint64_t h, uint64_t buffer, uint64_t offset, uint64_t size, uint32_t u32) {
    SglRenderPass *p = RENDER(h);
    SglBuffer b = SGL_OBJECT(SglBuffer, buffer);
    if (!p || offset > b.length || size > b.length - offset)
        return;
    p->index = b;
    p->offset = offset;
    p->type = u32 ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16;
}

void sgl_index(uint64_t h, uint64_t buffer) {
    sgl_index_ex(h, buffer, 0, 0, 1);
}

// Pipelines and groups may independently create the same sorted layout.
static bool sameLayout(SglLayout *a, SglLayout *b) {
    if (a == b)
        return true;
    if (!a || !b || a->count != b->count || a->dynamics != b->dynamics)
        return false;
    for (uint32_t i = 0; i < a->count; i++) {
        const SglEntry *x = &a->entries[i], *y = &b->entries[i];
        if (x->binding != y->binding || x->format != y->format || x->arrayCount != y->arrayCount ||
            x->visibility != y->visibility || x->kind != y->kind || x->resourceKind != y->resourceKind ||
            x->dynamicIndex != y->dynamicIndex)
            return false;
    }
    return true;
}

// Flat Metal indices depend on every preceding layout. Reflected Slang
// indices are entry-specific. Keep pending writes even across several switches.
static void switchLayout(SglBindings *bound, const SglPipelineLayout *old, const SglPipelineLayout *next,
                         const SglPlan *oldFragment, const SglPlan *fragment) {
    unsigned prefix = 0;
    if (old && !old->isSlang && !next->isSlang) {
        while (prefix < next->groupCount && prefix < old->groupCount &&
               sameLayout(old->layouts[prefix], next->layouts[prefix])) {
            // A depth-only PSO may have skipped the fragment bindings.
            if (fragment && fragment->count[prefix] != oldFragment->count[prefix])
                break;
            prefix++;
        }
    }
    bound->dirty |= (1u << next->groupCount) - (1u << prefix);
}

static bool changedSizes(const SglSizeTable *old, const SglSizeTable *next) {
    return next->count && (!old || old->slot != next->slot || old->count != next->count ||
                           memcmp(old->refs, next->refs, next->count * sizeof(SglSizeRef)));
}

void sgl_set_pipeline(uint64_t h, uint64_t pipeline) {
    SglRenderPass *p = RENDER(h);
    SglRenderPipeline *r = SGL_OBJECT(SglRenderPipeline *, pipeline);
    if (!p || !r || p->pipeline == r)
        return;
    SglRenderPipeline *old = p->pipeline;
    switchLayout(&p->bound, old ? &old->layout : NULL, &r->layout, old ? &old->fragment : NULL, &r->fragment);
    if (changedSizes(old ? &old->vertex.sizes : NULL, &r->vertex.sizes))
        p->bound.sizesDirty |= 1;
    if (changedSizes(old ? &old->fragment.sizes : NULL, &r->fragment.sizes))
        p->bound.sizesDirty |= 2;
    [p->metal setRenderPipelineState:r->state];
    if (!old || old->depth != r->depth)
        [p->metal setDepthStencilState:r->depth];
    if (!old || old->cull != r->cull)
        [p->metal setCullMode:r->cull];
    if (!old || old->winding != r->winding)
        [p->metal setFrontFacingWinding:r->winding];
    if (!old || old->clip != r->clip)
        [p->metal setDepthClipMode:r->clip];
    if (!old || old->bias != r->bias || old->slope != r->slope)
        [p->metal setDepthBias:r->bias slopeScale:r->slope clamp:0];
    p->pipeline = r;
}

void sgl_set_compute_pipeline(uint64_t h, uint64_t pipeline) {
    SglComputePass *p = COMPUTE(h);
    SglComputePipeline *r = SGL_OBJECT(SglComputePipeline *, pipeline);
    if (!p || !r || p->pipeline == r)
        return;
    SglComputePipeline *old = p->pipeline;
    switchLayout(&p->bound, old ? &old->layout : NULL, &r->layout, NULL, NULL);
    if (changedSizes(old ? &old->plan.sizes : NULL, &r->plan.sizes))
        p->bound.sizesDirty |= 4;
    p->pipeline = r;
    [p->metal setComputePipelineState:r->state];
}

static void bindGroup(SglBindings *b, uint32_t slot, uint64_t group, const uint32_t *offsets, size_t count) {
    SglGroup *g = SGL_OBJECT(SglGroup *, group);
    if (slot >= MaxGroups || !g || count != g->layout->dynamics || (count && !offsets))
        return;
    if (b->groups[slot] == g && !count)
        return;
    if (count) {
        for (unsigned i = 0; i < g->layout->count; i++) {
            unsigned j = g->layout->entries[i].dynamicIndex;
            if (j == UINT8_MAX)
                continue;
            SglBinding *binding = &g->bindings[i];
            NSUInteger capacity = [(SglBuffer)binding->object length];
            if (offsets[j] > capacity - binding->offset - binding->length) {
                b->invalid = true;
                fail(b->recorder->device, @"dynamic uniform range exceeds buffer");
                return;
            }
        }
    }
    b->groups[slot] = g;
    if (count)
        memcpy(b->offsets[slot], offsets, count * sizeof(*offsets));
    b->dirty |= 1u << slot;
}

void sgl_set_group_dynamic(uint64_t h, uint32_t slot, uint64_t group, const uint32_t *offsets, size_t count) {
    if (h)
        bindGroup(&RENDER(h)->bound, slot, group, offsets, count);
}

void sgl_set_group(uint64_t h, uint32_t slot, uint64_t group) {
    sgl_set_group_dynamic(h, slot, group, NULL, 0);
}

void sgl_set_compute_group_dynamic(uint64_t h, uint32_t slot, uint64_t group, const uint32_t *offsets,
                                   size_t count) {
    if (h)
        bindGroup(&COMPUTE(h)->bound, slot, group, offsets, count);
}

void sgl_set_compute_group(uint64_t h, uint32_t slot, uint64_t group) {
    sgl_set_compute_group_dynamic(h, slot, group, NULL, 0);
}

static inline void flushSizes(SglBindings *bound, const SglSizeTable *table, unsigned stage,
                              id<MTLRenderCommandEncoder> r, id<MTLComputeCommandEncoder> c) {
    if (!table->count || (!(bound->dirty & table->groupMask) && !(bound->sizesDirty & stage)))
        return;
    uint32_t sizes[MaxEntries] = {0};
    for (unsigned k = 0; k < table->count; k++) {
        SglSizeRef ref = table->refs[k];
        if (!ref.groupPlusOne)
            continue;
        SglGroup *group = bound->groups[ref.groupPlusOne - 1];
        if (group)
            sizes[k] = (uint32_t)group->bindings[ref.entry].length;
    }
    NSUInteger bytes = sizeof(*sizes) * table->count;
    if (stage == 1)
        [r setVertexBytes:sizes length:bytes atIndex:table->slot];
    else if (stage == 2)
        [r setFragmentBytes:sizes length:bytes atIndex:table->slot];
    else
        [c setBytes:sizes length:bytes atIndex:table->slot];
}

// The plan maps compact group entries to separate argument tables. Only the
// sizes payload follows the shader's declared list of storage bindings.
static inline void flush(SglBindings *bound, const SglPlan *plan, unsigned stage, id<MTLRenderCommandEncoder> r,
                         id<MTLComputeCommandEncoder> c) {
    for (unsigned g = 0; g < MaxGroups; g++) {
        if (!(bound->dirty & (1u << g)) || !bound->groups[g])
            continue;
        for (unsigned i = 0; i < plan->count[g]; i++) {
            SglSlot slot = plan->slots[g][i];
            SglBinding *b = &bound->groups[g]->bindings[slot.entry];
            NSUInteger index = slot.index;
            switch (slot.kind) {
                case 1: {
                    NSUInteger offset = b->offset;
                    if (slot.dynamicIndex != UINT8_MAX)
                        offset += bound->offsets[g][slot.dynamicIndex];
                    if (stage == 1)
                        [r setVertexBuffer:b->object offset:offset atIndex:index];
                    else if (stage == 2)
                        [r setFragmentBuffer:b->object offset:offset atIndex:index];
                    else
                        [c setBuffer:b->object offset:offset atIndex:index];
                    break;
                }
                case 2:
                    if (stage == 1)
                        [r setVertexTexture:b->object atIndex:index];
                    else if (stage == 2)
                        [r setFragmentTexture:b->object atIndex:index];
                    else
                        [c setTexture:b->object atIndex:index];
                    break;
                case 3:
                    if (stage == 1)
                        [r setVertexSamplerState:b->object atIndex:index];
                    else if (stage == 2)
                        [r setFragmentSamplerState:b->object atIndex:index];
                    else
                        [c setSamplerState:b->object atIndex:index];
                    break;
                default:
                    sgl_metal_bind_accel_resources(bound->recorder, stage, slot, b->object);
            }
        }
    }
    flushSizes(bound, &plan->sizes, stage, r, c);
    flushSizes(bound, &plan->inputSizes, stage, r, c);
}

static bool validGroups(SglBindings *bound, const SglPipelineLayout *layout) {
    for (unsigned g = 0; g < layout->groupCount; g++) {
        SglGroup *group = bound->groups[g];
        if (group ? !sameLayout(group->layout, layout->layouts[g]) : layout->layouts[g]->count != 0) {
            bound->invalid = true;
            fail(bound->recorder->device, @"missing or incompatible bind group");
            return false;
        }
    }
    return true;
}

static bool renderReady(SglRenderPass *p) {
    if (!p || !p->pipeline || p->bound.invalid)
        return false;
    if (p->bound.dirty || p->bound.sizesDirty) {
        if (!validGroups(&p->bound, &p->pipeline->layout))
            return false;
        flush(&p->bound, &p->pipeline->vertex, 1, p->metal, nil);
        flush(&p->bound, &p->pipeline->fragment, 2, p->metal, nil);
        p->bound.dirty = p->bound.sizesDirty = 0;
    }
    return true;
}

static bool computeReady(SglComputePass *p) {
    if (!p || !p->pipeline || p->bound.invalid)
        return false;
    if (p->bound.dirty || p->bound.sizesDirty) {
        if (!validGroups(&p->bound, &p->pipeline->layout))
            return false;
        flush(&p->bound, &p->pipeline->plan, 4, nil, p->metal);
        p->bound.dirty = p->bound.sizesDirty = 0;
    }
    return true;
}

void sgl_draw_vertices(uint64_t h, uint32_t first, uint32_t count) {
    SglRenderPass *p = RENDER(h);
    if (renderReady(p))
        [p->metal drawPrimitives:p->pipeline->primitive vertexStart:first vertexCount:count];
}

void sgl_draw_indexed(uint64_t h, uint32_t count, uint32_t instances, uint32_t first, int32_t base,
                      uint32_t instance) {
    SglRenderPass *p = RENDER(h);
    if (!renderReady(p) || !p->index)
        return;
    NSUInteger offset = p->offset + (NSUInteger)first * (p->type == MTLIndexTypeUInt32 ? 4 : 2);
    [p->metal drawIndexedPrimitives:p->pipeline->primitive
                         indexCount:count
                          indexType:p->type
                        indexBuffer:p->index
                  indexBufferOffset:offset
                      instanceCount:instances
                         baseVertex:base
                       baseInstance:instance];
}

void sgl_draw(uint64_t h, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t instance) {
    SglRenderPass *p = RENDER(h);
    if (indexed)
        sgl_draw_indexed(h, count, instances, 0, 0, instance);
    else if (renderReady(p))
        [p->metal drawPrimitives:p->pipeline->primitive
                     vertexStart:0
                     vertexCount:count
                   instanceCount:instances
                    baseInstance:instance];
}

void sgl_multi_draw_indexed_indirect(uint64_t h, uint64_t buffer, uint64_t offset, uint32_t count) {
    SglRenderPass *p = RENDER(h);
    if (!buffer || !renderReady(p) || !p->index)
        return;
    for (unsigned i = 0; i < count; i++, offset += sizeof(MTLDrawIndexedPrimitivesIndirectArguments))
        [p->metal drawIndexedPrimitives:p->pipeline->primitive
                              indexType:p->type
                            indexBuffer:p->index
                      indexBufferOffset:p->offset
                         indirectBuffer:SGL_OBJECT(SglBuffer, buffer)
                   indirectBufferOffset:offset];
}

void sgl_multi_draw_indirect(uint64_t h, uint64_t buffer, uint64_t offset, uint32_t count) {
    SglRenderPass *p = RENDER(h);
    if (!buffer || !renderReady(p))
        return;
    for (unsigned i = 0; i < count; i++, offset += sizeof(MTLDrawPrimitivesIndirectArguments))
        [p->metal drawPrimitives:p->pipeline->primitive
                  indirectBuffer:SGL_OBJECT(SglBuffer, buffer)
            indirectBufferOffset:offset];
}

void sgl_draw_indexed_indirect(uint64_t h, uint64_t b, uint64_t offset) {
    sgl_multi_draw_indexed_indirect(h, b, offset, 1);
}

void sgl_draw_indirect(uint64_t h, uint64_t b, uint64_t offset) {
    sgl_multi_draw_indirect(h, b, offset, 1);
}

void sgl_dispatch(uint64_t h, uint32_t x, uint32_t y, uint32_t z) {
    SglComputePass *p = COMPUTE(h);
    if (computeReady(p))
        [p->metal dispatchThreadgroups:MTLSizeMake(x, y, z) threadsPerThreadgroup:p->pipeline->threads];
}

void sgl_dispatch_indirect(uint64_t h, uint64_t b, uint64_t offset) {
    SglComputePass *p = COMPUTE(h);
    if (b && computeReady(p))
        [p->metal dispatchThreadgroupsWithIndirectBuffer:SGL_OBJECT(SglBuffer, b)
                                    indirectBufferOffset:offset
                                   threadsPerThreadgroup:p->pipeline->threads];
}
