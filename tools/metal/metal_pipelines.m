// SPDX-License-Identifier: MIT OR Apache-2.0
#import "metal_internal.h"
@implementation SglRenderPipeline
@end
@implementation SglComputePipeline
@end

static NSString *utf8(const void *bytes, size_t len) {
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
}

static bool slangPlan(SglPlan *plan, const uint64_t *layouts, size_t count, uint8_t stage,
                      const SglMslResult *result, int *sizesSlot) {
    bool buffers[31] = {0}, textures[128] = {0}, samplers[16] = {0};
    for (size_t j = 0; j < result->bindings_len; j++) {
        SglMslBinding b = result->bindings[j];
        bool *used = b.resource_kind == 2 ? textures : b.resource_kind == 3 ? samplers : buffers;
        unsigned limit = used == textures ? 128 : used == samplers ? 16 : stage == 1 ? 23 : 31;
        if (b.metal_index >= limit || used[b.metal_index])
            return false;
        used[b.metal_index] = true;
        // Group 7 binding 0 uses the entry's //sgl:sizes list. Game input
        // binding 1+g gives byte lengths for group g indexed by binding.
        if (result->engine_layout && b.group == 7 && b.resource_kind == 1) {
            if (!b.binding) {
                if (*sizesSlot >= 0)
                    return false;
                *sizesSlot = b.metal_index;
            } else {
                SglSizeTable *table = &plan->inputSizes;
                if (b.binding > count || table->count)
                    return false;
                SglLayout *layout = SGL_OBJECT(SglLayout *, layouts[b.binding - 1]);
                table->slot = b.metal_index;
                table->groupMask = 1u << (b.binding - 1);
                for (unsigned i = 0; i < layout->count; i++) {
                    SglEntry e = layout->entries[i];
                    if (!(e.visibility & stage) || (e.kind != 2 && e.kind != 8))
                        continue;
                    if (e.binding >= MaxEntries)
                        return false;
                    table->refs[e.binding] = (SglSizeRef){b.binding, i};
                    table->count = MAX(table->count, e.binding + 1);
                }
                if (!table->count)
                    return false;
            }
            continue;
        }
        if (b.group >= count)
            return false;
        SglLayout *layout = SGL_OBJECT(SglLayout *, layouts[b.group]);
        unsigned i = 0;
        while (i < layout->count && layout->entries[i].binding != b.binding)
            i++;
        if (i == layout->count)
            return false;
        SglEntry e = layout->entries[i];
        if (!(e.visibility & stage) || e.resourceKind != b.resource_kind)
            return false;
        SglSlot *slots = plan->slots[b.group];
        for (unsigned k = 0; k < plan->count[b.group]; k++)
            if (slots[k].entry == i)
                return false;
        slots[plan->count[b.group]++] = (SglSlot){i, e.resourceKind, b.metal_index, e.dynamicIndex};
    }
    return true;
}

static bool parseDecimal(const char **p, NSUInteger *out) {
    const char *s = *p;
    if (*s < '0' || *s > '9')
        return false;
    uint64_t v = 0;
    while (*s >= '0' && *s <= '9') {
        uint64_t d = (uint64_t)(*s - '0');
        if (v > (UINT64_MAX - d) / 10)
            return false;
        v = v * 10 + d;
        s++;
    }
    if (v > NSUIntegerMax)
        return false;
    *out = (NSUInteger)v;
    *p = s;
    return true;
}

static void skipHorizontal(const char **s) {
    while (**s == ' ' || **s == '\t')
        (*s)++;
}

static bool parsePosDec(const char **s, NSUInteger *value) {
    skipHorizontal(s);
    return parseDecimal(s, value) && *value && (!**s || **s == ' ' || **s == '\t');
}

// Offline records carry a slot after the entry name. Runtime Slang gets it
// from reflection. Both list group:binding pairs in the shader's table order.
static bool parseSizes(const char *s, SglPlan *plan, const uint64_t *layouts, size_t count,
                       uint8_t stage, unsigned buffers, int sizesSlot) {
    NSUInteger slot = sizesSlot;
    if (sizesSlot < 0 && (!parsePosDec(&s, &slot) || slot >= 31 ||
        (plan && (slot < buffers || (stage == 1 && slot >= 23)))))
        return false;
    if (plan && plan->sizes.count)
        return false;
    unsigned n = 0;
    skipHorizontal(&s);
    while (*s) {
        NSUInteger g, b;
        if (n == MaxSizes || !parseDecimal(&s, &g) || *s++ != ':' || !parseDecimal(&s, &b) ||
            (*s && *s != ' ' && *s != '\t'))
            return false;
        if (plan) {
            if (g >= count)
                return false;
            SglLayout *layout = SGL_OBJECT(SglLayout *, layouts[g]);
            unsigned i = 0;
            while (i < layout->count && layout->entries[i].binding != b)
                i++;
            if (i == layout->count || !(layout->entries[i].visibility & stage) ||
                (layout->entries[i].kind != 2 && layout->entries[i].kind != 8))
                return false;
            plan->sizes.groupMask |= 1u << g;
            plan->sizes.refs[n] = (SglSizeRef){g + 1, i};
        }
        n++;
        skipHorizontal(&s);
    }
    if (!n)
        return false;
    if (plan) {
        plan->sizes.slot = slot;
        plan->sizes.count = n;
    }
    return true;
}

// MSL has no required local size. Offline compilers preserve numthreads
// in the leading comment block, one record per compute entry.
static bool shaderMetadata(NSString *source, NSString *entry, MTLSize *threads, SglPlan *plan,
                            const uint64_t *layouts, size_t count, uint8_t stage, unsigned buffers, int sizesSlot) {
    bool declared = false, found = false;
    if (threads)
        *threads = MTLSizeMake(1, 1, 1);
    const char *want = entry.UTF8String;
    if (!want)
        return false;
    size_t wantLen = strlen(want);
    for (NSUInteger at = 0; at < source.length;) {
        NSUInteger start = at, end;
        [source getLineStart:NULL end:&at contentsEnd:&end forRange:NSMakeRange(at, 0)];
        NSString *line = [source substringWithRange:NSMakeRange(start, end - start)];
        const char *s = line.UTF8String;
        if (!s || strlen(s) != [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding])
            return false;
        skipHorizontal(&s);
        if (*s == '\0')
            continue;
        if (s[0] != '/' || s[1] != '/')
            break;
        bool sizes = strncmp(s, "//sgl:sizes", 11) == 0;
        if (!sizes && (!threads || strncmp(s, "//sgl:workgroup", 15) != 0))
            continue;
        s += sizes ? 11 : 15;
        if (*s != ' ' && *s != '\t')
            return false;
        skipHorizontal(&s);
        const char *nameStart = s;
        while (*s && *s != ' ' && *s != '\t')
            s++;
        size_t nameLen = (size_t)(s - nameStart);
        if (!nameLen)
            return false;
        bool match = nameLen == wantLen && !memcmp(nameStart, want, wantLen);
        if (sizes) {
            if (!parseSizes(s, match ? plan : NULL, layouts, count, stage, buffers, sizesSlot))
                return false;
            continue;
        }
        declared = true;
        NSUInteger x = 0, y = 0, z = 0;
        if (!parsePosDec(&s, &x) || !parsePosDec(&s, &y) || !parsePosDec(&s, &z))
            return false;
        skipHorizontal(&s);
        if (*s != '\0')
            return false;
        if (match && !found) {
            *threads = MTLSizeMake(x, y, z);
            found = true;
        }
    }
    return (!declared || found) && (sizesSlot < 0 || plan->sizes.count);
}

static bool setConstant(MTLFunctionConstantValues *values, MTLFunctionConstant *constant, NSString *text) {
    const char *s = text.UTF8String;
    if (!s || !*s || strlen(s) >= 64 || strlen(s) != [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding])
        return false;
    char *end;
    if (constant.type == MTLDataTypeFloat) {
        float value = strtof(s, &end);
        if (*end || !isfinite(value))
            return false;
        [values setConstantValue:&value type:constant.type atIndex:constant.index];
        return true;
    }
    int64_t n = strtoll(s, &end, 10);
    if (*end)
        return false;
    if (constant.type == MTLDataTypeBool && (n == 0 || n == 1)) {
        bool value = n;
        [values setConstantValue:&value type:constant.type atIndex:constant.index];
    } else if (constant.type == MTLDataTypeInt && n >= INT32_MIN && n <= INT32_MAX) {
        int32_t value = (int32_t)n;
        [values setConstantValue:&value type:constant.type atIndex:constant.index];
    } else if (constant.type == MTLDataTypeUInt && n >= 0 && n <= UINT32_MAX) {
        uint32_t value = (uint32_t)n;
        [values setConstantValue:&value type:constant.type atIndex:constant.index];
    } else {
        return false;
    }
    return true;
}

static id<MTLFunction> specialize(id<MTLLibrary> library, NSString *name, NSString *defs) {
    id<MTLFunction> fn = [library newFunctionWithName:name];
    if (!fn) {
        NSLog(@"sgl.metal missing library entry %@", name);
        return nil;
    }
    NSDictionary<NSString *, MTLFunctionConstant *> *constants = fn.functionConstantsDictionary;
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    for (NSString *line in [defs componentsSeparatedByString:@"\n"]) {
        if (!line.length)
            continue;
        NSArray<NSString *> *parts = [line componentsSeparatedByString:@"="];
        if (parts.count != 2 || !parts[0].length || !parts[1].length) {
            NSLog(@"sgl.metal %@: expected constant NAME=VALUE", name);
            return nil;
        }
        // A preset can include constants used only by other entry points.
        NSString *key = parts[0];
        MTLFunctionConstant *constant = constants[key] ?: constants[[@"fc_" stringByAppendingString:key]];
        if (constant && !setConstant(values, constant, parts[1])) {
            NSLog(@"sgl.metal %@: invalid value for function constant %@", name, key);
            return nil;
        }
    }
    if (!constants.count)
        return fn;
    // Specialize even with no overrides to honor is_function_constant_defined defaults.
    NSError *err = nil;
    fn = [library newFunctionWithName:name constantValues:values error:&err];
    if (!fn)
        NSLog(@"sgl.metal %@: %@", name, err);
    return fn;
}

// Keep reflection with the compiled library. Binding plans still depend on
// the caller's layouts and must be checked for every pipeline.
@interface SglRuntimeLibrary : NSObject {
  @public
    id<MTLLibrary> library;
    NSString *metadata;
    SglMslResult slang;
}
@end
@implementation SglRuntimeLibrary
- (void)dealloc {
    sgl_msl_free(&slang);
}
@end

static SglRuntimeLibrary *compileLibrary(SglDevice *d, SglShader *shader, uint8_t stage,
                                         NSString *name, NSString *defs) {
    SglRuntimeLibrary *compiled = [SglRuntimeLibrary new];
    MTLCompileOptions *options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion3_1;
    options.mathMode = MTLMathModeFast;
    options.preserveInvariance = YES;
    NSString *source = nil;
    if (shader->language == MSL) {
        source = utf8(shader->source.bytes, shader->source.length);
        if (defs.length) {
            NSMutableDictionary *macros = [NSMutableDictionary new];
            for (NSString *line in [defs componentsSeparatedByString:@"\n"]) {
                if (!line.length)
                    continue;
                NSArray *parts = [line componentsSeparatedByString:@"="];
                if (parts.count != 2)
                    return nil;
                macros[parts[0]] = parts[1];
            }
            options.preprocessorMacros = macros;
        }
        compiled->metadata = source;
    } else {
        SglMslResult *result = &compiled->slang;
        if (!sgl_slang_to_msl(shader->source.bytes, shader->source.length, stage, name.UTF8String,
                              defs.UTF8String, result)) {
            if (result->error)
                NSLog(@"sgl.metal %@: %s", name, result->error);
            return nil;
        }
        source = utf8(result->msl_source, result->msl_len);
        free(result->msl_source);
        result->msl_source = NULL;
    }
    if (!source)
        return nil;
    NSError *err = nil;
    compiled->library = [d->metal newLibraryWithSource:source options:options error:&err];
    if (!compiled->library) {
        NSLog(@"sgl.metal %@: %@", name, err);
        return nil;
    }
    return compiled;
}

static SglRuntimeLibrary *runtimeLibrary(SglDevice *d, SglShader *shader, uint8_t stage,
                                         NSString *name, NSString *defs) {
    // MSL contains all entry points, whereas Slang emits one stage per library.
    // Key by immutable source so released shader addresses can safely be reused.
    NSArray *key = shader->language == MSL ? @[ shader->source, defs ] : @[ shader->source, defs, @(stage), name ];
    @synchronized (d->runtimeLibraries) {
        SglRuntimeLibrary *compiled = [d->runtimeLibraries objectForKey:key];
        if (!compiled) {
            compiled = compileLibrary(d, shader, stage, name, defs);
            if (compiled)
                [d->runtimeLibraries setObject:compiled forKey:key];
        }
        return compiled;
    }
}

// Compile one independent argument table per stage. Slots 23..30 are
// reserved for vertex streams, so even a sizes table can never alias one.
static id<MTLFunction> function(SglDevice *d, SglShader *shader, const uint64_t *layouts, size_t count,
                                uint8_t stage, const uint8_t *entry, size_t len, const uint8_t *overrides,
                                size_t bytes, SglPlan *plan, MTLSize *threads) {
    if (!shader || !len || !entry || (bytes && !overrides) || count > MaxGroups || (count && !layouts))
        return nil;
    unsigned buffers = 0, textures = 0, samplers = 0;
    for (unsigned g = 0; g < count; g++) {
        SglLayout *l = SGL_OBJECT(SglLayout *, layouts[g]);
        if (!l)
            return nil;
        if (shader->language == Slang)
            continue;
        for (unsigned i = 0; i < l->count; i++) {
            SglEntry e = l->entries[i];
            if (!(e.visibility & stage))
                continue;
            unsigned slot = e.resourceKind == 2 ? textures++ : e.resourceKind == 3 ? samplers++ : buffers++;
            plan->slots[g][plan->count[g]++] = (SglSlot){i, e.resourceKind, slot, e.dynamicIndex};
        }
    }
    if (buffers > (stage == 1 ? 23 : 31) || textures > 128 || samplers > 16)
        return nil;
    NSString *name = utf8(entry, len);
    NSString *defs = utf8(overrides, bytes);
    if (!name || !defs)
        return nil;
    if (shader->language == MetalLibrary) {
        unsigned i = stage == 2 && shader->libraries[1] ? 1 : 0;
        if (!shaderMetadata(shader->metadata[i], name, threads, plan, layouts, count, stage, buffers, -1))
            return nil;
        return specialize(shader->libraries[i], name, [shader->constants stringByAppendingString:defs]);
    }
    SglRuntimeLibrary *compiled = runtimeLibrary(d, shader, stage, name, defs);
    if (!compiled)
        return nil;
    if (shader->language == MSL) {
        if (!shaderMetadata(compiled->metadata, name, threads, plan, layouts, count, stage, buffers, -1))
            return nil;
    } else {
        const SglMslResult *result = &compiled->slang;
        int sizesSlot = -1;
        if (!slangPlan(plan, layouts, count, stage, result, &sizesSlot))
            return nil;
        if (sizesSlot >= 0 && !shaderMetadata(utf8(shader->source.bytes, shader->source.length), name, NULL,
                                              plan, layouts, count, stage, 0, sizesSlot))
            return nil;
        if (threads)
            *threads = MTLSizeMake(result->workgroup_size[0], result->workgroup_size[1], result->workgroup_size[2]);
        name = @(result->entry_name);
    }
    return [compiled->library newFunctionWithName:name];
}

static void markImmutable(MTLPipelineBufferDescriptorArray *buffers, const uint64_t *layouts, size_t count,
                          const SglPlan *plan, const uint32_t *attrs, size_t an) {
    for (unsigned g = 0; g < count; g++) {
        SglLayout *l = SGL_OBJECT(SglLayout *, layouts[g]);
        if (!l)
            continue;
        for (unsigned i = 0; i < plan->count[g]; i++) {
            SglSlot slot = plan->slots[g][i];
            if (slot.kind == 2 || slot.kind == 3 || slot.index >= 31)
                continue;
            SglEntry e = l->entries[slot.entry];
            bool immutable = slot.kind != 1 || e.kind == 1 || e.kind == 2 || e.kind == 28;
            if (immutable)
                buffers[slot.index].mutability = MTLMutabilityImmutable;
        }
    }
    if (plan->sizes.count)
        buffers[plan->sizes.slot].mutability = MTLMutabilityImmutable;
    if (plan->inputSizes.count)
        buffers[plan->inputSizes.slot].mutability = MTLMutabilityImmutable;
    for (size_t i = 0; i < an; i += 6) {
        uint32_t slot = attrs[i];
        if (slot < 8)
            buffers[30 - slot].mutability = MTLMutabilityImmutable;
    }
}

// Called after function() has validated the layout list.
static void retainLayouts(SglPipelineLayout *layout, SglShader *shader, const uint64_t *handles, size_t count) {
    layout->isSlang = shader->language == Slang;
    layout->groupCount = count;
    for (size_t i = 0; i < count; i++)
        layout->layouts[i] = SGL_OBJECT(SglLayout *, handles[i]);
}

static _Thread_local uint64_t pipeline_creations;
uint64_t sgl_pipeline_creations(void) { return pipeline_creations; }

static uint64_t compute_pipeline_impl(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t count,
                                 const uint8_t *entry, size_t len, const uint8_t *overrides, size_t bytes) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    if (!d)
        return 0;
    @autoreleasepool {
        SglComputePipeline *p = [SglComputePipeline new];
        MTLComputePipelineDescriptor *desc = [MTLComputePipelineDescriptor new];
        id<MTLFunction> fn = function(d, SGL_OBJECT(SglShader *, shader), layouts, count, 4, entry, len,
                                      overrides, bytes, &p->plan, &p->threads);
        if (!fn)
            return fail(d, @"compute function creation failed");
        retainLayouts(&p->layout, SGL_OBJECT(SglShader *, shader), layouts, count);
        desc.computeFunction = fn;
        markImmutable(desc.buffers, layouts, count, &p->plan, NULL, 0);
        NSError *err = nil;
        if (d->archive) {
            desc.binaryArchives = d->archiveSources;
            p->state = [d->metal newComputePipelineStateWithDescriptor:desc
                                                               options:MTLPipelineOptionFailOnBinaryArchiveMiss
                                                            reflection:nil
                                                                 error:nil];
            if (!p->state || d->archiveSources.count > 1) {
                if (![d->archive addComputePipelineFunctionsWithDescriptor:desc error:&err])
                    NSLog(@"sgl.metal archive: %@", err);
                else if (!p->state)
                    d->archiveDirty = true;
            }
        }
        if (!p->state) {
            p->state = [d->metal newComputePipelineStateWithDescriptor:desc
                                                               options:MTLPipelineOptionNone
                                                            reflection:nil
                                                                 error:&err];
        }
        if (!p->state)
            return fail(d, err.localizedDescription);
        MTLSize axis = d->metal.maxThreadsPerThreadgroup;
        NSUInteger maxTotal = p->state.maxTotalThreadsPerThreadgroup;
        if (!p->threads.width || !p->threads.height || !p->threads.depth ||
            p->threads.width > axis.width || p->threads.height > axis.height ||
            p->threads.depth > axis.depth || p->threads.width > maxTotal ||
            p->threads.height > maxTotal / p->threads.width ||
            p->threads.depth > maxTotal / (p->threads.width * p->threads.height))
            return fail(d, @"invalid workgroup size");
        return owned(p);
    }
}

uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t count,
                                 const uint8_t *entry, size_t len, const uint8_t *overrides, size_t bytes) {
    uint64_t id = compute_pipeline_impl(device, shader, layouts, count, entry, len, overrides, bytes);
    if (id) ++pipeline_creations;
    return id;
}

uint64_t sgl_compute_pipeline(uint64_t d, uint64_t s, uint64_t l0, uint64_t l1, const uint8_t *entry,
                              size_t len, const uint8_t *overrides, size_t bytes) {
    uint64_t layouts[] = {l0, l1};
    return compute_pipeline_impl(d, s, layouts, l1 ? 2 : !!l0, entry, len, overrides, bytes);
}

static void target(MTLRenderPipelineColorAttachmentDescriptor *a, uint32_t format, uint32_t blend,
                   uint32_t mask) {
    a.pixelFormat = sgl_metal_format(format);
    a.writeMask = (mask & 1 ? MTLColorWriteMaskRed : 0) | (mask & 2 ? MTLColorWriteMaskGreen : 0) |
                  (mask & 4 ? MTLColorWriteMaskBlue : 0) | (mask & 8 ? MTLColorWriteMaskAlpha : 0);
    if (!blend)
        return;
    const MTLBlendFactor one = MTLBlendFactorOne, zero = MTLBlendFactorZero, alpha = MTLBlendFactorSourceAlpha,
                         inv = MTLBlendFactorOneMinusSourceAlpha, constant = MTLBlendFactorBlendColor;
    const MTLBlendFactor factors[][4] = {{alpha, inv, zero, one},
                                         {one, one, one, one},
                                         {one, inv, one, inv},
                                         {alpha, inv, one, inv},
                                         {alpha, one, one, inv},
                                         {one, inv, one, zero},
                                         {MTLBlendFactorOneMinusDestinationColor, one, one, zero},
                                         {one, one, one, zero},
                                         {constant, MTLBlendFactorOneMinusBlendColor, zero, one},
                                         {zero, alpha, zero, alpha},
                                         {constant, zero, MTLBlendFactorBlendAlpha, zero},
                                         {one, inv, zero, inv}};
    const MTLBlendFactor *f = factors[blend - 1];
    a.blendingEnabled = YES;
    a.sourceRGBBlendFactor = f[0];
    a.destinationRGBBlendFactor = f[1];
    a.sourceAlphaBlendFactor = f[2];
    a.destinationAlphaBlendFactor = f[3];
}

static bool attributes(MTLRenderPipelineDescriptor *desc, const uint32_t *a, size_t n) {
    if (n % 6 || n > 16 * 6 || (n && !a))
        return false;
    if (!n)
        return true;
    const MTLVertexFormat formats[] = {0,
                                       MTLVertexFormatFloat2,
                                       MTLVertexFormatFloat3,
                                       MTLVertexFormatFloat4,
                                       MTLVertexFormatUShort4Normalized,
                                       MTLVertexFormatFloat,
                                       MTLVertexFormatUInt};
    const uint32_t sizes[] = {0, 8, 12, 16, 8, 4, 4};
    MTLVertexDescriptor *vd = [MTLVertexDescriptor new];
    for (size_t i = 0; i < n; i += 6) {
        uint32_t slot = a[i], stride = a[i + 1], step = a[i + 2], loc = a[i + 3], off = a[i + 4],
                 fmt = a[i + 5];
        if (slot >= 8 || (!i && slot) || (i && (slot < a[i - 6] || slot > a[i - 6] + 1)) ||
            (i && slot == a[i - 6] && (stride != a[i - 5] || step != a[i - 4])) || step > 1 || loc >= 31 ||
            !fmt || fmt > 6 || stride % 4 || off % 4 || off > stride || sizes[fmt] > stride - off ||
            vd.attributes[loc].format)
            return false;
        vd.layouts[30 - slot].stride = stride;
        vd.layouts[30 - slot].stepFunction =
            step ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionPerVertex;
        vd.attributes[loc].format = formats[fmt];
        vd.attributes[loc].offset = off;
        vd.attributes[loc].bufferIndex = 30 - slot;
    }
    desc.vertexDescriptor = vd;
    return true;
}

static id<MTLDepthStencilState> depthState(SglDevice *d, const uint32_t *s) {
    MTLCompareFunction compare = sgl_metal_compare(s[6]);
    unsigned key = compare | (s[5] << 3) | (s[9] << 4);
    @synchronized (d) {
        if (d->depthStates[key])
            return d->depthStates[key];
        MTLDepthStencilDescriptor *depth = [MTLDepthStencilDescriptor new];
        depth.depthWriteEnabled = s[5];
        depth.depthCompareFunction = compare;
        if (s[9]) {
            MTLStencilDescriptor *st = [MTLStencilDescriptor new];
            st.stencilCompareFunction = s[9] == 1   ? MTLCompareFunctionAlways
                                        : s[9] == 2 ? MTLCompareFunctionEqual
                                                    : MTLCompareFunctionNotEqual;
            st.depthStencilPassOperation = s[9] == 1 ? MTLStencilOperationReplace : MTLStencilOperationKeep;
            st.readMask = 0xff;
            st.writeMask = s[9] == 1 ? 0xff : 0;
            depth.frontFaceStencil = depth.backFaceStencil = st;
        }
        d->depthStates[key] = [d->metal newDepthStencilStateWithDescriptor:depth];
        return d->depthStates[key];
    }
}

static uint64_t renderPipeline(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t count,
                               const uint8_t *vs, size_t vn, const uint8_t *fs, size_t fn,
                               const uint32_t *targets, size_t tn, const uint32_t *s, const uint8_t *overrides,
                               size_t bytes, const uint32_t *attrs, size_t an, bool extended) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    SglShader *module = SGL_OBJECT(SglShader *, shader);
    if (!d || !module || !s || !vn || vn > 256 || fn > 256 || tn % 3 || tn > MaxColors * 3 ||
        (tn && (!targets || !fn)) || ![d->metal supportsTextureSampleCount:s[0]] || s[1] > 1 || s[2] > 2 ||
        s[3] > 3 || s[5] > 1 || s[6] > 6 || s[9] > 3 || (s[9] && s[4] < 22) || (!tn && !s[4]) ||
        (s[4] && s[4] != 6 && s[4] != 22 && s[4] != 23) ||
        ((s[4] == 0 || s[4] == 22) && (s[5] || s[6] || s[7] || s[8])))
        return 0;
    @autoreleasepool {
        SglRenderPipeline *p = [SglRenderPipeline new];
        MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
        desc.rasterSampleCount = s[0];
        p->primitive = s[1] ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle;
        p->cull = s[2] == 2 ? MTLCullModeBack : s[2] ? MTLCullModeFront : MTLCullModeNone;
        p->winding = s[3] & 1 ? MTLWindingClockwise : MTLWindingCounterClockwise;
        p->clip = s[3] & 2 ? MTLDepthClipModeClamp : MTLDepthClipModeClip;
        p->bias = (int32_t)s[7];
        memcpy(&p->slope, &s[8], 4);
        if (!isfinite(p->slope) || !attributes(desc, attrs, an))
            return 0;
        bool hasColorWrite = false;
        for (size_t i = 0; i < tn; i += 3) {
            uint32_t f = targets[i], blend = targets[i + 1], mask = targets[i + 2];
            bool validBlend = extended ? blend <= 11 : (blend <= 3 || blend == 12);
            if (f > 21 || f == 6 || !validBlend || mask > 15 ||
                (!f && (!extended || blend || mask)))
                return 0;
            if (f) {
                uint32_t effMask = !extended && !mask ? 15 : mask;
                if (effMask != 0)
                    hasColorWrite = true;
                target(desc.colorAttachments[i / 3], f, blend, effMask);
            }
        }
        if (s[4] == 6 || s[4] == 23)
            desc.depthAttachmentPixelFormat = sgl_metal_format(s[4]);
        if (s[4] >= 22)
            desc.stencilAttachmentPixelFormat = sgl_metal_format(s[4]);
        p->depth = depthState(d, s);
        if (!p->depth)
            return fail(d, @"depth state creation failed");
        id<MTLFunction> vfn =
            function(d, module, layouts, count, 1, vs, vn, overrides, extended ? bytes : 0, &p->vertex, NULL);
        id<MTLFunction> ffn =
            fn ? function(d, module, layouts, count, 2, fs, fn, overrides, bytes, &p->fragment, NULL) : nil;
        if (!vfn || (fn && !ffn))
            return fail(d, @"render function creation failed");
        retainLayouts(&p->layout, module, layouts, count);
        desc.vertexFunction = vfn;
        if (ffn)
            desc.fragmentFunction = ffn;
        markImmutable(desc.vertexBuffers, layouts, count, &p->vertex, attrs, an);
        if (fn)
            markImmutable(desc.fragmentBuffers, layouts, count, &p->fragment, NULL, 0);
        NSError *err = nil;
        // Metal's binary archive serializer rejects pipelines whose fragment
        // stage is absent or eliminated (depth-only / zero color write mask)
        // on Apple Silicon ("expecting 'fragment' stage"), discarding the
        // entire archive on exit. Keep hits from the previous run in the
        // replacement too, but never rewrite the file on a fully warm run.
        if (d->archive && desc.fragmentFunction && hasColorWrite) {
            desc.binaryArchives = d->archiveSources;
            p->state = [d->metal newRenderPipelineStateWithDescriptor:desc
                                                              options:MTLPipelineOptionFailOnBinaryArchiveMiss
                                                           reflection:nil
                                                                error:nil];
            if (!p->state || d->archiveSources.count > 1) {
                if (![d->archive addRenderPipelineFunctionsWithDescriptor:desc error:&err])
                    NSLog(@"sgl.metal archive: %@", err);
                else if (!p->state)
                    d->archiveDirty = true;
            }
        }
        if (!p->state) {
            p->state = [d->metal newRenderPipelineStateWithDescriptor:desc error:&err];
        }
        if (!p->state)
            return fail(d, err.localizedDescription);
        return owned(p);
    }
}

uint64_t sgl_pipeline_3d(uint64_t d, uint64_t shader, const uint64_t *layouts, size_t count, const uint8_t *vs,
                         size_t vn, const uint8_t *fs, size_t fn, const uint32_t *targets, size_t tn,
                         const uint32_t *state, size_t sn, const uint8_t *overrides, size_t bytes,
                         const uint32_t *attrs, size_t an) {
    if (sn != 10 || !state || (state[0] != 1 && state[0] != 4) || bytes > 8192)
        return 0;
    uint64_t id = renderPipeline(d, shader, layouts, count, vs, vn, fs, fn, targets, tn, state, overrides, bytes,
                          attrs, an, true);
    if (id) ++pipeline_creations;
    return id;
}

uint64_t sgl_pipeline_ex(uint64_t d, uint64_t shader, uint64_t l0, uint64_t l1, const uint8_t *vs, size_t vn,
                         const uint8_t *fs, size_t fn, const uint32_t *targets, size_t tn, uint32_t samples,
                         uint32_t depth, const uint8_t *overrides, size_t bytes, const uint32_t *attrs,
                         size_t an) {
    if (!tn || tn > 12)
        return 0;
    uint64_t layouts[] = {l0, l1};
    uint32_t state[] = {samples, 0, 0, 0, depth ? 6 : 0, depth >= 2, !!depth, depth == 3, 0, 0};
    float slope = depth == 3 ? 1.2f : 0;
    memcpy(&state[8], &slope, 4);
    return renderPipeline(d, shader, layouts, l1 ? 2 : !!l0, vs, vn, fs, fn, targets, tn, state, overrides,
                          bytes, attrs, an, false);
}

uint64_t sgl_pipeline(uint64_t d, uint64_t shader, uint64_t l0, uint64_t l1, const uint8_t *vs, size_t vn,
                      const uint8_t *fs, size_t fn, uint32_t format, uint32_t samples, uint32_t depth,
                      uint32_t blend, const uint8_t *name, size_t len, const uint32_t *attrs, size_t an) {
    uint32_t targets[] = {format, blend, 0};
    if (blend > 3 || (len && !name))
        return 0;
    NSString *defs = len ? [utf8(name, len) stringByAppendingString:@"=1"] : @"";
    return sgl_pipeline_ex(d, shader, l0, l1, vs, vn, fs, fn, targets, 3, samples, depth,
                           (const uint8_t *)defs.UTF8String,
                           [defs lengthOfBytesUsingEncoding:NSUTF8StringEncoding], attrs, an);
}
