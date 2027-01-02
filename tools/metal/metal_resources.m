// SPDX-License-Identifier: MIT OR Apache-2.0
#import "metal_internal.h"
#include "metal_library.h"
@implementation SglShader
@end
@implementation SglLayout
@end
@implementation SglGroup
@end

uint64_t sgl_limit(uint64_t device, uint32_t which) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    if (!d)
        return 0;
    // Apple family 7+ limits. Storage and sampled textures share one table.
    // https://developer.apple.com/metal/Metal-Feature-Set-Tables.pdf
    switch (which) {
        case 0:
#if defined(__MAC_26_0)
            if ([d->metal supportsFamily:MTLGPUFamilyApple10])
                return 32768;
#endif
            return 16384;
        case 1:
            return d->metal.maxBufferLength;
        case 2:
            return MIN(d->metal.maxBufferLength, UINT32_MAX); // Storage byte lengths are u32
        case 3:
        case 9:
        case 11:
        case 12:
        case 16:
        case 24:
        case 25:
        case 28:
        case 30: // Native MSL shader source
            return 1;
        case 4:
        case 6:
            return 128;
        case 5:
            return d->metal.supports32BitFloatFiltering;
        case 7:
            return MaxGroups;
        case 8:
            return 65535;
        case 10:
            return d->metal.supportsBCTextureCompression;
        case 13:
        case 14:
            return 2048;
        case 15:
            return 128; // implicit image block, bytes per sample
        case 26:
            return 4096;
        case 29:
            return d->archive != nil;
        default:
            return sgl_metal_rt_limits(d, which);
    }
}

uint64_t sgl_buffer(uint64_t device, uint64_t size, uint32_t usage) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    if (!d || !size)
        return 0;
    if (size > d->metal.maxBufferLength)
        return fail(d, @"buffer exceeds device limit");
    bool shared = (usage & 3) != 0;
    return resource(
        d,
        [d->metal newBufferWithLength:size
                              options:shared ? MTLResourceStorageModeShared : MTLResourceStorageModePrivate],
        @"buffer allocation failed");
}

// Suballocate one or more upload pages per pending command buffer. Recycle a
// page only after its blits have completed, never while the GPU reads it.
@interface SglUploadPage : NSObject {
  @public
    SglBuffer buffer;
    NSUInteger used;
    id<MTLCommandBuffer> owner;
}
@end
@implementation SglUploadPage
@end

enum { UploadPageBytes = 1024 * 1024, IdleUploadPages = 3 };

// Sweep once per upload batch and after a blocking poll. Keep a small
// working set without mutating the queue from a GPU completion thread.
void sgl_metal_reclaim_uploads(SglQueue *q) {
    unsigned idle = 0;
    for (NSUInteger i = q->pages.count; i > 0; i--) {
        SglUploadPage *page = q->pages[i - 1];
        if (page->owner && page->owner.status < MTLCommandBufferStatusCompleted)
            continue;
        page->owner = nil;
        if (page->buffer.length > UploadPageBytes || ++idle > IdleUploadPages)
            [q->pages removeObjectAtIndex:i - 1];
    }
}

static SglBuffer stage(SglQueue *q, NSUInteger bytes, NSUInteger *offset) {
    if (!q->uploads) {
        sgl_metal_reclaim_uploads(q);
        q->uploads = [q->metal commandBuffer];
    }
    // An intervening acceleration copy ends the blit encoder only.
    if (!q->blit) {
        q->blit = [q->uploads blitCommandEncoder];
        if (!q->blit) {
            fail(q->device, @"upload encoder allocation failed");
            return nil;
        }
    }
    SglUploadPage *p = q->current;
    if (!p || bytes > p->buffer.length - p->used) {
        p = nil;
        for (SglUploadPage *candidate in q->pages) {
            if (!candidate->owner && candidate->buffer.length >= bytes) {
                p = candidate;
                break;
            }
        }
        if (!p) {
            p = [SglUploadPage new];
            NSUInteger capacity = MAX(UploadPageBytes, (bytes + 15) & ~(NSUInteger)15);
            if (capacity > q->device->metal.maxBufferLength) {
                fail(q->device, @"upload exceeds device buffer limit");
                return nil;
            }
            p->buffer = [q->device->metal
                newBufferWithLength:capacity
                            options:MTLResourceStorageModeShared | MTLResourceCPUCacheModeWriteCombined];
            if (!p->buffer) {
                fail(q->device, @"upload page allocation failed");
                return nil;
            }
            [q->pages addObject:p];
        }
        p->owner = q->uploads;
        p->used = 0;
        q->current = p;
    }
    *offset = p->used;
    p->used += (bytes + 15) & ~(NSUInteger)15;
    return p->buffer;
}

void sgl_metal_flush_uploads(SglQueue *q) {
    if (!q->uploads)
        return;
    [q->blit endEncoding];
    sgl_metal_commit(q, q->uploads);
    q->uploads = nil;
    q->current = nil;
    q->blit = nil;
}

void sgl_write_offset(uint64_t queue, uint64_t buffer, uint64_t offset, const uint8_t *data, size_t len) {
    SglQueue *q = SGL_OBJECT(SglQueue *, queue);
    SglBuffer dst = SGL_OBJECT(SglBuffer, buffer);
    if (!q || !data || !len || offset > dst.length || len > dst.length - offset)
        return;
    @autoreleasepool {
        NSUInteger start;
        SglBuffer src = stage(q, len, &start);
        if (!src)
            return;
        memcpy((uint8_t *)src.contents + start, data, len);
        [q->blit copyFromBuffer:src sourceOffset:start toBuffer:dst destinationOffset:offset size:len];
    }
}

void sgl_write(uint64_t q, uint64_t b, const uint8_t *data, size_t len) {
    sgl_write_offset(q, b, 0, data, len);
}

void sgl_rows(uint64_t q, uint64_t b, const float (*data)[4], size_t rows) {
    if (rows <= SIZE_MAX / sizeof(*data))
        sgl_write(q, b, (const uint8_t *)data, rows * sizeof(*data));
}

typedef struct {
    MTLPixelFormat pixel;
    uint8_t bytes;
} Format;
static const Format formats[] = {{MTLPixelFormatInvalid, 0},         {MTLPixelFormatRGBA8Unorm, 4},
                                 {MTLPixelFormatRGBA8Unorm_sRGB, 4}, {MTLPixelFormatBGRA8Unorm, 4},
                                 {MTLPixelFormatBGRA8Unorm_sRGB, 4}, {MTLPixelFormatRGBA16Float, 8},
                                 {MTLPixelFormatDepth32Float, 4},    {MTLPixelFormatR8Unorm, 1},
                                 {MTLPixelFormatRG8Uint, 2},         {MTLPixelFormatR16Float, 2},
                                 {MTLPixelFormatR32Float, 4},        {MTLPixelFormatRG16Float, 4},
                                 {MTLPixelFormatRG32Float, 8},       {MTLPixelFormatRGBA32Float, 16},
                                 {MTLPixelFormatR32Uint, 4},         {MTLPixelFormatRG8Unorm, 2},
                                 {MTLPixelFormatR16Uint, 2},         {MTLPixelFormatR8Uint, 1},
                                 {MTLPixelFormatRG11B10Float, 4},    {MTLPixelFormatRGB10A2Unorm, 4},
                                 {MTLPixelFormatRG32Uint, 8},        {MTLPixelFormatRGBA32Uint, 16},
                                 {MTLPixelFormatStencil8, 1},        {MTLPixelFormatDepth32Float_Stencil8, 8},
                                 {MTLPixelFormatBC7_RGBAUnorm, 16},  {MTLPixelFormatBC7_RGBAUnorm_sRGB, 16},
                                 {MTLPixelFormatBC6H_RGBUfloat, 16}, {MTLPixelFormatEAC_RGBA8, 16},
                                 {MTLPixelFormatASTC_4x4_LDR, 16}};
MTLPixelFormat sgl_metal_format(uint32_t code) {
    return code <= 28 ? formats[code].pixel : MTLPixelFormatInvalid;
}

static uint64_t texture(uint64_t device, uint32_t w, uint32_t h, uint32_t layers, uint32_t mips, uint32_t fmt,
                        uint32_t samples, uint32_t usage, bool volume) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    if (!d || !w || !h || !layers || !mips || !sgl_metal_format(fmt) ||
        ![d->metal supportsTextureSampleCount:samples])
        return 0;
    if (samples > 1 && (layers > 1 || mips > 1))
        return 0;
    MTLTextureDescriptor *t = [MTLTextureDescriptor new];
    t.width = w;
    t.height = h;
    t.pixelFormat = formats[fmt].pixel;
    t.textureType = volume        ? MTLTextureType3D
                    : samples > 1 ? MTLTextureType2DMultisample
                    : layers > 1  ? MTLTextureType2DArray
                                  : MTLTextureType2D;
    t.depth = volume ? layers : 1;
    t.arrayLength = volume ? 1 : layers;
    t.mipmapLevelCount = mips;
    t.sampleCount = samples;
    t.storageMode = MTLStorageModePrivate;
    MTLTextureUsage flags = 0;
    if (usage & 12)
        flags |= MTLTextureUsageShaderRead;
    if (usage & 8)
        flags |= MTLTextureUsageShaderWrite;
    if (usage & 16)
        flags |= MTLTextureUsageRenderTarget;
    if (fmt <= 4 || (fmt >= 23 && fmt <= 25))
        flags |= MTLTextureUsagePixelFormatView;
    t.usage = flags;
    return resource(d, [d->metal newTextureWithDescriptor:t], @"texture allocation failed");
}

uint64_t sgl_texture_ex(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t mips, uint32_t f,
                        uint32_t samples, uint32_t usage) {
    return texture(d, w, h, layers, mips, f, samples, usage, false);
}

uint64_t sgl_texture(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t f, uint32_t samples,
                     uint32_t usage) {
    return texture(d, w, h, layers, 1, f, samples, usage, false);
}

uint64_t sgl_texture_3d(uint64_t d, uint32_t w, uint32_t h, uint32_t depth, uint32_t mips, uint32_t f,
                        uint32_t usage) {
    return texture(d, w, h, depth, mips, f, 1, usage, true);
}

// Combined depth/stencil needs an explicit plane and blit option. The
// driver's buffer transfers only describe whole texels or compressed blocks.
uint32_t sgl_metal_transfer_format(SglTexture texture) {
    MTLPixelFormat pixel = texture.pixelFormat;
    if (texture.sampleCount != 1 || pixel == MTLPixelFormatDepth32Float_Stencil8)
        return 0;
    for (uint32_t f = 1; f <= 28; f++)
        if (formats[f].pixel == pixel)
            return f;
    return 0;
}

void sgl_write_texture_3d(uint64_t queue, uint64_t tex, uint32_t x, uint32_t y, uint32_t z, uint32_t mip,
                          uint32_t w, uint32_t h, uint32_t depth, uint32_t pitch, uint32_t rows,
                          const uint8_t *data, size_t len) {
    SglQueue *q = SGL_OBJECT(SglQueue *, queue);
    SglTexture dst = SGL_OBJECT(SglTexture, tex);
    if (!q || !data || !w || !h || !depth || mip >= dst.mipmapLevelCount)
        return;
    bool volume = dst.textureType == MTLTextureType3D;
    NSUInteger slices = volume ? MAX(1, dst.depth >> mip) : dst.arrayLength;
    if ((uint64_t)z + depth > slices)
        return;
    uint32_t f = sgl_metal_transfer_format(dst);
    if (!f)
        return;
    NSUInteger block = f >= 24 ? 4 : 1;
    NSUInteger width = MAX(1, dst.width >> mip), height = MAX(1, dst.height >> mip);
    if (x >= width || y >= height || x % block || y % block || w > width - x + block - 1 ||
        h > height - y + block - 1)
        return;
    NSUInteger row = ((w + block - 1) / block) * formats[f].bytes;
    NSUInteger lines = (h + block - 1) / block;
    if (pitch < row || len < row || (depth > 1 && rows < lines) ||
        (depth - 1ull) * rows + lines - 1 > (len - row) / pitch)
        return;
    // Repack padded input (including a short final row) into block-aligned Metal rows.
    @autoreleasepool {
        NSUInteger image = row * lines, start;
        SglBuffer src = stage(q, image * depth, &start);
        if (!src)
            return;
        uint8_t *bytes = (uint8_t *)src.contents + start;
        for (NSUInteger i = 0; i < depth; i++) {
            const uint8_t *base = data + i * rows * pitch;
            if (row == pitch)
                memcpy(bytes + i * image, base, image);
            else
                for (NSUInteger j = 0; j < lines; j++)
                    memcpy(bytes + i * image + j * row, base + j * pitch, row);
        }
        for (NSUInteger i = 0; i < (volume ? 1 : depth); i++) {
            [q->blit copyFromBuffer:src
                       sourceOffset:start + i * image
                  sourceBytesPerRow:row
                sourceBytesPerImage:volume ? image : 0
                         sourceSize:MTLSizeMake(MIN(w, width - x), MIN(h, height - y), volume ? depth : 1)
                          toTexture:dst
                   destinationSlice:volume ? 0 : z + i
                   destinationLevel:mip
                  destinationOrigin:MTLOriginMake(x, y, volume ? z : 0)];
        }
    }
}

void sgl_write_texture(uint64_t q, uint64_t t, uint32_t x, uint32_t y, uint32_t layer, uint32_t w, uint32_t h,
                       uint32_t pitch, const uint8_t *data, size_t len) {
    sgl_write_texture_3d(q, t, x, y, layer, 0, w, h, 1, pitch, 0, data, len);
}

uint64_t sgl_view_ex(uint64_t texture, uint32_t dim, uint32_t base, uint32_t layers, uint32_t mip,
                     uint32_t mips, uint32_t format, uint32_t aspect) {
    SglTexture t = SGL_OBJECT(SglTexture, texture);
    if (!dim || dim > 5 || !layers || !mips || format > 28 || aspect > 2 ||
        (uint64_t)base + layers > t.arrayLength || (uint64_t)mip + mips > t.mipmapLevelCount ||
        (dim == 1 && layers != 1) || (dim == 3 && layers != 6) || (dim == 4 && layers % 6) ||
        ((dim == 5) != (t.textureType == MTLTextureType3D)) || (t.sampleCount > 1 && dim != 1))
        return 0;
    const MTLTextureType types[] = {0,
                                    MTLTextureType2D,
                                    MTLTextureType2DArray,
                                    MTLTextureTypeCube,
                                    MTLTextureTypeCubeArray,
                                    MTLTextureType3D};
    MTLTextureType type = t.sampleCount > 1 ? t.textureType : types[dim];
    MTLPixelFormat pixel = format ? formats[format].pixel : t.pixelFormat;
    if (t.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) {
        // A depth texture reads the depth plane directly. X32 exposes the stencil plane.
        if (aspect == 1)
            pixel = t.pixelFormat;
        if (aspect == 2)
            pixel = MTLPixelFormatX32_Stencil8;
    }
    if (pixel == t.pixelFormat && type == t.textureType && layers == t.arrayLength &&
        mips == t.mipmapLevelCount)
        return owned(t);
    return owned([t newTextureViewWithPixelFormat:pixel
                                      textureType:type
                                           levels:NSMakeRange(mip, mips)
                                           slices:NSMakeRange(base, layers)]);
}

uint64_t sgl_view_mip(uint64_t t, uint32_t base, uint32_t layers, uint32_t mip, uint32_t mips, uint32_t f) {
    return sgl_view_ex(t, layers == 1 ? 1 : 2, base, MAX(layers, 1), mip, mips, f, 0);
}

uint64_t sgl_view(uint64_t t, uint32_t base, uint32_t layers) {
    return sgl_view_mip(t, base, layers, 0, (uint32_t)SGL_OBJECT(SglTexture, t).mipmapLevelCount, 0);
}
MTLCompareFunction sgl_metal_compare(uint32_t code) {
    const MTLCompareFunction modes[] = {MTLCompareFunctionAlways,       MTLCompareFunctionLessEqual,
                                        MTLCompareFunctionGreaterEqual, MTLCompareFunctionGreater,
                                        MTLCompareFunctionLess,         MTLCompareFunctionAlways,
                                        MTLCompareFunctionEqual};
    return modes[code];
}

static uint64_t sampler(uint64_t device, uint32_t mag, uint32_t min, uint32_t mip, uint32_t compare, uint32_t u,
                        uint32_t v, uint32_t w, uint32_t aniso) {
    SglDevice *d = SGL_OBJECT(SglDevice *, device);
    if (!d || mag > 1 || min > 1 || mip > 2 || compare > 6 || u > 2 || v > 2 || w > 2 || aniso < 1 ||
        aniso > 16)
        return 0;
    const MTLSamplerAddressMode addr[] = {MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeRepeat,
                                          MTLSamplerAddressModeMirrorRepeat};
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.supportArgumentBuffers = YES;
    s.magFilter = mag ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    s.minFilter = min ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    s.mipFilter = mip == 2 ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
    s.lodMaxClamp = mip ? 32 : 0.25;
    s.sAddressMode = addr[u];
    s.tAddressMode = addr[v];
    s.rAddressMode = addr[w];
    s.maxAnisotropy = aniso;
    if (compare)
        s.compareFunction = sgl_metal_compare(compare);
    return resource(d, [d->metal newSamplerStateWithDescriptor:s], @"sampler allocation failed");
}

uint64_t sgl_sampler_filter(uint64_t d, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t aniso) {
    return sampler(d, !!linear, !!linear, linear && repeat ? 2 : 1, !!compare, !!repeat, !!repeat, 0,
                   linear ? MAX(aniso, 1) : 1);
}

uint64_t sgl_sampler(uint64_t d, uint32_t compare, uint32_t repeat, uint32_t aniso) {
    return sgl_sampler_filter(d, 1, compare, repeat, aniso);
}

uint64_t sgl_sampler_ex(uint64_t d, uint32_t linear, uint32_t mip, uint32_t compare, uint32_t u, uint32_t v,
                        uint32_t w, uint32_t aniso) {
    if (mip > 1 || (aniso > 1 && (!linear || !mip)))
        return 0;
    return sampler(d, linear, linear, mip + 1, compare, u, v, w, aniso);
}

uint64_t sgl_sampler_material(uint64_t d, uint32_t mag, uint32_t min, uint32_t mip, uint32_t u, uint32_t v,
                              uint32_t aniso) {
    if (aniso > 1 && (!mag || !min || mip != 2))
        return 0;
    return sampler(d, mag, min, mip, 0, u, v, 0, aniso);
}

static uint64_t libraryShader(SglDevice *d, const uint8_t *source, size_t len) {
    NSString *text = [[NSString alloc] initWithBytes:source length:len encoding:NSUTF8StringEncoding];
    if (!text || memchr(source, 0, len))
        return fail(d, @"invalid Metal library descriptor");
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    NSArray<NSString *> *keys = [lines.firstObject componentsSeparatedByString:@" "];
    if (keys.count < 2 || keys.count > 3)
        return fail(d, @"expected one or two Metal library keys");
    SglShader *shader = [SglShader new];
    shader->language = MetalLibrary;
    for (NSUInteger i = 0; i < keys.count - 1; i++) {
        NSString *key = keys[i + 1];
        SglMetalLibrary data;
        if (!sgl_metal_library(key.UTF8String, &data))
            return fail(d, [NSString stringWithFormat:@"unknown Metal library '%@'", key]);
        @synchronized (d->libraries) {
            id<MTLLibrary> library = d->libraries[key];
            if (!library) {
                // The archive owns this static storage. Neither copy nor free it.
                dispatch_data_t bytes = dispatch_data_create(data.bytes, data.length, NULL, ^{});
                NSError *err = nil;
                library = [d->metal newLibraryWithData:bytes error:&err];
                if (!library)
                    return fail(d, [NSString stringWithFormat:@"loading Metal library %@: %@", key, err]);
                d->libraries[key] = library;
            }
            shader->libraries[i] = library;
        }
        shader->metadata[i] = [text stringByAppendingFormat:@"\n%s", data.metadata];
    }
    NSMutableString *constants = [NSMutableString new];
    NSString *prefix = @"//sgl:constant ";
    for (NSString *line in lines) {
        if (![line hasPrefix:@"//sgl:constant"])
            continue;
        if (![line hasPrefix:prefix] || line.length == prefix.length)
            return fail(d, @"expected Metal constant NAME=VALUE");
        [constants appendFormat:@"%@\n", [line substringFromIndex:prefix.length]];
    }
    shader->constants = constants;
    return owned(shader);
}

uint64_t sgl_shader(uint64_t device, const uint8_t *source, size_t len) {
    if (!device || !source || !len)
        return 0;
    SglLanguage language;
    if (len >= 9 && !memcmp(source, "//sgl:msl", 9))
        language = MSL;
    else if (len >= 11 && !memcmp(source, "//sgl:slang", 11))
        language = Slang;
    else if (len >= 14 && !memcmp(source, "//sgl:library ", 14)) {
        @autoreleasepool {
            return libraryShader(SGL_OBJECT(SglDevice *, device), source, len);
        }
    } else
        return 0;
    SglShader *shader = [SglShader new];
    shader->source = [[NSData alloc] initWithBytes:source length:len];
    shader->language = language;
    return owned(shader);
}

static uint64_t layout(uint64_t device, const uint32_t *words, size_t n, unsigned stride) {
    if (!device || (n && !words) || n % stride || n / stride > MaxEntries)
        return 0;
    SglLayout *l = [SglLayout new];
    for (size_t i = 0; i < n; i += stride) {
        uint32_t binding = words[i], vis = words[i + 1], k = words[i + 2], fmt = stride == 4 ? words[i + 3] : 0;
        bool storage = (k >= 13 && k <= 15) || (k >= 24 && k <= 27);
        if (!vis || vis > 7 || !k || k > (stride == 4 ? 30 : 7) ||
            (storage ? (!fmt || fmt > 21 || fmt == 2 || fmt == 4 || fmt == 6) : fmt != 0))
            return 0;
        uint8_t kind = k == 1 || k == 2 || k == 8 || k == 28 ? 1
                       : k == 3 || k == 4 || k == 9          ? 3
                       : k == 30                             ? 4
                                                             : 2;
        unsigned j = l->count;
        while (j && l->entries[j - 1].binding > binding) {
            l->entries[j] = l->entries[j - 1];
            j--;
        }
        if (j && l->entries[j - 1].binding == binding)
            return 0;
        l->entries[j] = (SglEntry){binding, fmt, 0, vis, k, kind, UINT8_MAX};
        l->count++;
    }
    for (unsigned i = 0; i < l->count; i++) {
        if (l->entries[i].kind == 28)
            l->entries[i].dynamicIndex = l->dynamics++;
    }
    return owned(l);
}

uint64_t sgl_layout(uint64_t d, const uint32_t *words, size_t n) {
    return layout(d, words, n, 3);
}

uint64_t sgl_layout_ex(uint64_t d, const uint32_t *words, size_t n) {
    return layout(d, words, n, 4);
}

static uint64_t group(uint64_t device, uint64_t layout, const uint64_t *words, size_t n, unsigned stride) {
    SglLayout *l = SGL_OBJECT(SglLayout *, layout);
    if (!device || !l || (n && !words) || n != stride * l->count)
        return 0;
    SglGroup *g = [SglGroup new];
    g->layout = l;
    const uint8_t resourceKinds[] = {0, 1, 3, 2, 4};
    for (size_t i = 0; i < n; i += stride) {
        uint64_t binding = words[i], kind = words[i + 1], handle = words[i + 2];
        NSUInteger off = stride == 5 ? words[i + 3] : 0, len = stride == 5 ? words[i + 4] : 0;
        if (!handle || !kind || kind > 4 || (kind != 1 && (off || len)))
            return 0;
        unsigned j = 0;
        while (j < l->count && l->entries[j].binding != binding)
            j++;
        if (j == l->count || g->bindings[j].object || l->entries[j].resourceKind != resourceKinds[kind])
            return 0;
        if (kind == 1) {
            NSUInteger capacity = SGL_OBJECT(SglBuffer, handle).length;
            if (off >= capacity || len > capacity - off)
                return 0;
            if (!len)
                len = capacity - off;
        }
        g->bindings[j] = (SglBinding){SGL_OBJECT(id, handle), off, len};
    }
    return owned(g);
}

uint64_t sgl_group(uint64_t d, uint64_t l, const uint64_t *words, size_t n) {
    return group(d, l, words, n, 3);
}

uint64_t sgl_group_ex(uint64_t d, uint64_t l, const uint64_t *words, size_t n) {
    return group(d, l, words, n, 5);
}

void sgl_retain(uint32_t kind, uint64_t h) {
    if (h && ((kind >= 1 && kind <= 9) || kind == 12 || kind == 13))
        (void)CFBridgingRetain(SGL_OBJECT(id, h));
}

void sgl_retain_view(uint64_t h) {
    sgl_retain(3, h);
}

void sgl_release(uint32_t kind, uint64_t h) {
    if (h && ((kind >= 1 && kind <= 9) || (kind >= 12 && kind <= 14)))
        (void)CFBridgingRelease((void *)h);
}
