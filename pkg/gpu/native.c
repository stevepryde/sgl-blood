// SPDX-License-Identifier: MIT OR Apache-2.0
// Borrow host-owned wgpu-native handles. Errors use the host's device scopes.
#include "driver.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <webgpu/wgpu.h>

#define GPU(type, h) ((WGPU##type)(uintptr_t)(h))
#define HANDLE(ptr) ((SglHandle)(uintptr_t)(ptr))

static WGPUTextureFormat texture_format(uint32_t code) {
    switch (code) {
    case 1: return WGPUTextureFormat_RGBA8Unorm;
    case 2: return WGPUTextureFormat_RGBA8UnormSrgb;
    case 3: return WGPUTextureFormat_BGRA8Unorm;
    case 4: return WGPUTextureFormat_BGRA8UnormSrgb;
    case 5: return WGPUTextureFormat_RGBA16Float;
    case 6: return WGPUTextureFormat_Depth32Float;
    case 7: return WGPUTextureFormat_R8Unorm;
    case 8: return WGPUTextureFormat_RG8Uint;
    case 9: return WGPUTextureFormat_R16Float;
    case 10: return WGPUTextureFormat_R32Float;
    case 11: return WGPUTextureFormat_RG16Float;
    case 12: return WGPUTextureFormat_RG32Float;
    case 13: return WGPUTextureFormat_RGBA32Float;
    case 14: return WGPUTextureFormat_R32Uint;
    case 15: return WGPUTextureFormat_RG8Unorm;
    case 16: return WGPUTextureFormat_R16Uint;
    case 17: return WGPUTextureFormat_R8Uint;
    default: return WGPUTextureFormat_Undefined;
    }
}

uint64_t sgl_limit(SglHandle device, uint32_t which) {
    if (which == 3) return wgpuDeviceHasFeature(GPU(Device, device), (WGPUFeatureName)WGPUNativeFeature_TextureAdapterSpecificFormatFeatures);
    if (which == 5) return wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_Float32Filterable);
    WGPULimits limits = WGPU_LIMITS_INIT;
    if (wgpuDeviceGetLimits(GPU(Device, device), &limits) != WGPUStatus_Success) return 0;
    switch (which) {
    case 0: return limits.maxTextureDimension2D;
    case 1: return limits.maxBufferSize;
    case 2: return limits.maxStorageBufferBindingSize;
    case 4: return limits.maxStorageTexturesPerShaderStage;
    default: return 0;
    }
}

SglHandle sgl_buffer(SglHandle device, uint64_t size, uint32_t usage) {
    WGPUBufferDescriptor d = WGPU_BUFFER_DESCRIPTOR_INIT;
    d.size = size;
    d.usage = usage;
    return HANDLE(wgpuDeviceCreateBuffer(GPU(Device, device), &d));
}

void sgl_write(SglHandle queue, SglHandle buffer, const uint8_t *bytes, size_t length) {
    wgpuQueueWriteBuffer(GPU(Queue, queue), GPU(Buffer, buffer), 0, bytes, length);
}

void sgl_rows(SglHandle queue, SglHandle buffer, const float (*data)[4], size_t rows) {
    wgpuQueueWriteBuffer(GPU(Queue, queue), GPU(Buffer, buffer), 0, data, rows * sizeof *data);
}

SglHandle sgl_texture(SglHandle device, uint32_t w, uint32_t h, uint32_t layers,
                      uint32_t format, uint32_t samples, uint32_t usage) {
    return sgl_texture_ex(device, w, h, layers, 1, format, samples, usage);
}

SglHandle sgl_texture_ex(SglHandle device, uint32_t w, uint32_t h, uint32_t layers,
                         uint32_t mips, uint32_t format, uint32_t samples, uint32_t usage) {
    if (!mips || !texture_format(format)) return 0;
    WGPUTextureDescriptor d = WGPU_TEXTURE_DESCRIPTOR_INIT;
    d.mipLevelCount = mips;
    WGPUTextureFormat alternate;
    if (format <= 4) {
        alternate = texture_format(((format - 1) ^ 1) + 1);
        d.viewFormatCount = 1;
        d.viewFormats = &alternate;
    }
    d.size = (WGPUExtent3D){w, h, layers};
    d.format = texture_format(format);
    d.sampleCount = samples;
    d.usage = usage;
    return HANDLE(wgpuDeviceCreateTexture(GPU(Device, device), &d));
}

SglHandle sgl_view(SglHandle texture, uint32_t base, uint32_t layers) {
    return sgl_view_mip(texture, base, layers, 0, wgpuTextureGetMipLevelCount(GPU(Texture, texture)), 0);
}

SglHandle sgl_view_mip(SglHandle texture, uint32_t base, uint32_t layers, uint32_t mip, uint32_t mips, uint32_t format) {
    if (!mips || (format && !texture_format(format))) return 0;
    WGPUTextureViewDescriptor d = WGPU_TEXTURE_VIEW_DESCRIPTOR_INIT;
    d.baseMipLevel = mip;
    d.mipLevelCount = mips;
    d.format = texture_format(format);
    d.dimension = layers == 1 ? WGPUTextureViewDimension_2D : WGPUTextureViewDimension_2DArray;
    d.baseArrayLayer = base;
    d.arrayLayerCount = layers ? layers : 1;
    return HANDLE(wgpuTextureCreateView(GPU(Texture, texture), &d));
}

void sgl_retain(uint32_t kind, SglHandle handle) {
    if (!handle) return;
    switch (kind) {
    case 1: wgpuBufferAddRef(GPU(Buffer, handle)); break;
    case 2: wgpuSamplerAddRef(GPU(Sampler, handle)); break;
    case 3: wgpuTextureViewAddRef(GPU(TextureView, handle)); break;
    }
}

void sgl_retain_view(SglHandle view) {
    wgpuTextureViewAddRef(GPU(TextureView, view));
}

SglHandle sgl_sampler(SglHandle device, uint32_t compare, uint32_t repeat, uint32_t anisotropy) {
    return sgl_sampler_filter(device, 1, compare, repeat, anisotropy);
}

void sgl_write_texture(SglHandle queue, SglHandle texture, uint32_t x, uint32_t y, uint32_t layer,
                       uint32_t w, uint32_t h, uint32_t pitch, const uint8_t *data, size_t length) {
    if (!w || !h || !data) return;
    WGPUTexelCopyTextureInfo dst = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    dst.texture = GPU(Texture, texture);
    dst.origin = (WGPUOrigin3D){x, y, layer};
    uint64_t row = w;
    switch (wgpuTextureGetFormat(dst.texture)) {
    case WGPUTextureFormat_R8Unorm: case WGPUTextureFormat_R8Uint: break;
    case WGPUTextureFormat_RG8Unorm: case WGPUTextureFormat_RG8Uint:
    case WGPUTextureFormat_R16Float: case WGPUTextureFormat_R16Uint: row *= 2; break;
    case WGPUTextureFormat_RGBA16Float: case WGPUTextureFormat_RG32Float: row *= 8; break;
    case WGPUTextureFormat_RGBA32Float: row *= 16; break;
    default: row *= 4;
    }
    if (pitch < row || length < (uint64_t)(h - 1) * pitch + row) return;
    WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    layout.bytesPerRow = pitch;
    WGPUExtent3D size = {w, h, 1};
    wgpuQueueWriteTexture(GPU(Queue, queue), &dst, data, length, &layout, &size);
}

SglHandle sgl_sampler_filter(SglHandle device, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t anisotropy) {
    WGPUSamplerDescriptor d = WGPU_SAMPLER_DESCRIPTOR_INIT;
    d.minFilter = d.magFilter = linear ? WGPUFilterMode_Linear : WGPUFilterMode_Nearest;
    if (compare) d.compare = WGPUCompareFunction_LessEqual;
    if (repeat) {
        d.addressModeU = d.addressModeV = WGPUAddressMode_Repeat;
        if (linear) d.mipmapFilter = WGPUMipmapFilterMode_Linear;
    }
    d.maxAnisotropy = linear ? (uint16_t)anisotropy : 1;
    return HANDLE(wgpuDeviceCreateSampler(GPU(Device, device), &d));
}

SglHandle sgl_shader(SglHandle device, const uint8_t *source, size_t len) {
    WGPUShaderSourceWGSL wgsl = WGPU_SHADER_SOURCE_WGSL_INIT;
    wgsl.code = (WGPUStringView){(const char *)source, len};
    WGPUShaderModuleDescriptor d = WGPU_SHADER_MODULE_DESCRIPTOR_INIT;
    d.nextInChain = &wgsl.chain;
    return HANDLE(wgpuDeviceCreateShaderModule(GPU(Device, device), &d));
}

// Counts are slice lengths in elements. Layouts and groups use triples.
enum { MAX_BINDINGS = 32, MAX_ATTRIBUTES = 16, MAX_SLOTS = 8 };

static SglHandle layout_entries(SglHandle device, const uint32_t *words, size_t count, size_t stride) {
    if (count % stride || count / stride > MAX_BINDINGS) return 0;
    WGPUBindGroupLayoutEntry entries[MAX_BINDINGS];
    for (size_t i = 0; i < count / stride; ++i, words += stride) {
        WGPUBindGroupLayoutEntry e = WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT;
        e.binding = words[0];
        e.visibility = words[1];
        if (stride == 4) {
            if (!words[1] || words[1] > 7 || (words[2] < 13 && words[3])) return 0;
            for (size_t j = 0; j < i; ++j) if (entries[j].binding == e.binding) return 0;
        } else if (words[2] > 7) return 0;
        switch (words[2]) {
        case 1: e.buffer.type = WGPUBufferBindingType_Uniform; break;
        case 2: e.buffer.type = WGPUBufferBindingType_ReadOnlyStorage; break;
        case 3: e.sampler.type = WGPUSamplerBindingType_Filtering; break;
        case 4: e.sampler.type = WGPUSamplerBindingType_Comparison; break;
        case 5: case 6: case 7:
            e.texture.sampleType = words[2] == 7 ? WGPUTextureSampleType_Depth : WGPUTextureSampleType_Float;
            e.texture.viewDimension = words[2] == 5 ? WGPUTextureViewDimension_2D : WGPUTextureViewDimension_2DArray;
            break;
        case 8: e.buffer.type = WGPUBufferBindingType_Storage; break;
        case 9: e.sampler.type = WGPUSamplerBindingType_NonFiltering; break;
        case 10: case 11: case 12:
            e.texture.sampleType = words[2] == 10 ? WGPUTextureSampleType_UnfilterableFloat :
                                   words[2] == 11 ? WGPUTextureSampleType_Depth : WGPUTextureSampleType_Uint;
            e.texture.viewDimension = WGPUTextureViewDimension_2D;
            break;
        case 13: case 14: case 15:
            if (!words[3] || words[3] == 2 || words[3] == 4 || words[3] == 6 || !texture_format(words[3])) return 0;
            e.storageTexture.access = words[2] == 13 ? WGPUStorageTextureAccess_WriteOnly :
                                      words[2] == 14 ? WGPUStorageTextureAccess_ReadOnly : WGPUStorageTextureAccess_ReadWrite;
            e.storageTexture.format = texture_format(words[3]);
            e.storageTexture.viewDimension = WGPUTextureViewDimension_2D;
            break;
        default: return 0;
        }
        entries[i] = e;
    }
    WGPUBindGroupLayoutDescriptor d = WGPU_BIND_GROUP_LAYOUT_DESCRIPTOR_INIT;
    d.entryCount = count / stride;
    d.entries = entries;
    return HANDLE(wgpuDeviceCreateBindGroupLayout(GPU(Device, device), &d));
}

SglHandle sgl_layout(SglHandle device, const uint32_t *words, size_t count) {
    return layout_entries(device, words, count, 3);
}

SglHandle sgl_layout_ex(SglHandle device, const uint32_t *words, size_t count) {
    return layout_entries(device, words, count, 4);
}

SglHandle sgl_group(SglHandle device, SglHandle layout, const uint64_t *words, size_t count) {
    if (count % 3 || count / 3 > MAX_BINDINGS) return 0;
    WGPUBindGroupEntry entries[MAX_BINDINGS];
    for (size_t i = 0; i < count / 3; ++i, words += 3) {
        WGPUBindGroupEntry e = WGPU_BIND_GROUP_ENTRY_INIT;
        e.binding = (uint32_t)words[0];
        switch (words[1]) {
        case 1: e.buffer = GPU(Buffer, words[2]); break;
        case 2: e.sampler = GPU(Sampler, words[2]); break;
        case 3: e.textureView = GPU(TextureView, words[2]); break;
        default: return 0;
        }
        entries[i] = e;
    }
    WGPUBindGroupDescriptor d = WGPU_BIND_GROUP_DESCRIPTOR_INIT;
    d.layout = GPU(BindGroupLayout, layout);
    d.entryCount = count / 3;
    d.entries = entries;
    return HANDLE(wgpuDeviceCreateBindGroup(GPU(Device, device), &d));
}

static SglHandle pipeline(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
                          const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                          const uint32_t *targets, size_t n, uint32_t samples, uint32_t depth,
                          const WGPUConstantEntry *constants, size_t constant_count,
                          const uint32_t *attribs, size_t count) {
    if (count % 6 || count / 6 > MAX_ATTRIBUTES) return 0;
    WGPUVertexAttribute attributes[MAX_ATTRIBUTES];
    WGPUVertexBufferLayout buffers[MAX_SLOTS];
    size_t slots = 0;
    for (size_t i = 0; i < count / 6; ++i, attribs += 6) {
        uint32_t slot = attribs[0];
        if (slot >= MAX_SLOTS || slot > slots || (slots > 0 && slot < slots - 1)) return 0;
        if (slot == slots) {
            buffers[slot] = WGPU_VERTEX_BUFFER_LAYOUT_INIT;
            buffers[slot].arrayStride = attribs[1];
            buffers[slot].stepMode = attribs[2] ? WGPUVertexStepMode_Instance : WGPUVertexStepMode_Vertex;
            buffers[slot].attributes = &attributes[i];
            ++slots;
        }
        WGPUVertexAttribute a = WGPU_VERTEX_ATTRIBUTE_INIT;
        a.shaderLocation = attribs[3];
        a.offset = attribs[4];
        switch (attribs[5]) {
        case 1: a.format = WGPUVertexFormat_Float32x2; break;
        case 2: a.format = WGPUVertexFormat_Float32x3; break;
        case 3: a.format = WGPUVertexFormat_Float32x4; break;
        case 4: a.format = WGPUVertexFormat_Unorm16x4; break;
        default: return 0;
        }
        attributes[i] = a;
        ++buffers[slot].attributeCount;
    }

    WGPUBlendState mix[4];
    WGPUColorTargetState colors[4];
    for (size_t i = 0; i < n; ++i, targets += 3) {
        WGPUTextureFormat fmt = texture_format(targets[0]);
        uint32_t blend = targets[1];
        if (fmt == WGPUTextureFormat_Undefined || blend > 3 || targets[2] > 15) return 0;
        mix[i] = WGPU_BLEND_STATE_INIT;
        mix[i].color.srcFactor = blend == 1 ? WGPUBlendFactor_SrcAlpha : WGPUBlendFactor_One;
        mix[i].color.dstFactor = blend == 2 ? WGPUBlendFactor_One : WGPUBlendFactor_OneMinusSrcAlpha;
        mix[i].alpha.srcFactor = blend == 1 ? WGPUBlendFactor_Zero : WGPUBlendFactor_One;
        mix[i].alpha.dstFactor = blend == 3 ? WGPUBlendFactor_OneMinusSrcAlpha : WGPUBlendFactor_One;
        colors[i] = WGPU_COLOR_TARGET_STATE_INIT;
        colors[i].format = fmt;
        colors[i].blend = blend ? &mix[i] : NULL;
        colors[i].writeMask = targets[2] ? targets[2] : WGPUColorWriteMask_All;
    }
    WGPUFragmentState fragment = WGPU_FRAGMENT_STATE_INIT;
    fragment.module = GPU(ShaderModule, shader);
    fragment.entryPoint = (WGPUStringView){(const char *)fs, fs_len};
    fragment.constantCount = constant_count;
    fragment.constants = constants;
    fragment.targetCount = n;
    fragment.targets = colors;

    WGPUDepthStencilState z = WGPU_DEPTH_STENCIL_STATE_INIT;
    z.format = WGPUTextureFormat_Depth32Float;
    z.depthCompare = WGPUCompareFunction_LessEqual;
    z.depthWriteEnabled = depth >= 2 ? WGPUOptionalBool_True : WGPUOptionalBool_False;
    if (depth == 3) {
        z.depthBias = 1;
        z.depthBiasSlopeScale = 1.2f;
    }
    WGPUBindGroupLayout groups[] = {GPU(BindGroupLayout, layout0), GPU(BindGroupLayout, layout1)};
    WGPUPipelineLayoutDescriptor layout = WGPU_PIPELINE_LAYOUT_DESCRIPTOR_INIT;
    layout.bindGroupLayoutCount = layout1 ? 2 : 1;
    layout.bindGroupLayouts = groups;
    WGPURenderPipelineDescriptor d = WGPU_RENDER_PIPELINE_DESCRIPTOR_INIT;
    d.layout = wgpuDeviceCreatePipelineLayout(GPU(Device, device), &layout);
    d.label = fragment.entryPoint;
    d.vertex.module = fragment.module;
    d.vertex.entryPoint = (WGPUStringView){(const char *)vs, vs_len};
    d.vertex.bufferCount = slots;
    d.vertex.buffers = buffers;
    d.depthStencil = depth ? &z : NULL;
    d.multisample.count = samples;
    d.fragment = &fragment;
    WGPURenderPipeline pipeline = wgpuDeviceCreateRenderPipeline(GPU(Device, device), &d);
    wgpuPipelineLayoutRelease(d.layout);
    return HANDLE(pipeline);
}

SglHandle sgl_pipeline(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
                       const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                       uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
                       const uint8_t *override_name, size_t name_len,
                       const uint32_t *attribs, size_t count) {
    const uint32_t target[] = {format, blend, 0};
    WGPUConstantEntry entry = WGPU_CONSTANT_ENTRY_INIT;
    entry.key = (WGPUStringView){(const char *)override_name, name_len};
    entry.value = 1;
    return pipeline(device, shader, layout0, layout1, vs, vs_len, fs, fs_len, target, 1,
                    samples, depth, &entry, name_len ? 1 : 0, attribs, count);
}

static int valid_decimal(const char *s, size_t len) {
    size_t i = 0;
    if (i < len && (s[i] == '+' || s[i] == '-')) ++i;
    size_t int_digits = 0;
    while (i < len && s[i] >= '0' && s[i] <= '9') { ++i; ++int_digits; }
    size_t frac_digits = 0;
    if (i < len && s[i] == '.') {
        ++i;
        while (i < len && s[i] >= '0' && s[i] <= '9') { ++i; ++frac_digits; }
    }
    if (!int_digits && !frac_digits) return 0;
    if (i < len && (s[i] == 'e' || s[i] == 'E')) {
        ++i;
        if (i < len && (s[i] == '+' || s[i] == '-')) ++i;
        size_t exp_digits = 0;
        while (i < len && s[i] >= '0' && s[i] <= '9') { ++i; ++exp_digits; }
        if (!exp_digits) return 0;
    }
    return i == len;
}

static int overrides(const uint8_t *data, size_t length, WGPUConstantEntry *entries, size_t *count) {
    size_t n = 0;
    while (length) {
        const uint8_t *nl = memchr(data, '\n', length);
        size_t line = nl ? (size_t)(nl - data) : length;
        const uint8_t *eq = memchr(data, '=', line);
        if (!eq || eq == data || n == 32) return 0;
        size_t key = (size_t)(eq - data), digits = line - key - 1;
        char number[64], *end;
        if (!digits || digits >= sizeof number) return 0;
        memcpy(number, eq + 1, digits);
        number[digits] = 0;
        if (!valid_decimal(number, digits)) return 0;
        entries[n] = WGPU_CONSTANT_ENTRY_INIT;
        entries[n].key = (WGPUStringView){(const char *)data, key};
        entries[n].value = strtod(number, &end);
        if (end != number + digits || !isfinite(entries[n].value)) return 0;
        ++n;
        if (!nl) break;
        data = nl + 1;
        length -= line + 1;
    }
    *count = n;
    return 1;
}

SglHandle sgl_pipeline_ex(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
                          const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                          const uint32_t *targets, size_t words, uint32_t samples, uint32_t depth,
                          const uint8_t *data, size_t length, const uint32_t *attribs, size_t count) {
    if (!words || words % 3 || words > 12) return 0;
    WGPUConstantEntry entries[32];
    size_t n;
    if (!overrides(data, length, entries, &n)) return 0;
    return pipeline(device, shader, layout0, layout1, vs, vs_len, fs, fs_len, targets, words / 3,
                    samples, depth, entries, n, attribs, count);
}

SglHandle sgl_begin_mrt(SglHandle encoder, const SglHandle *views, size_t count,
                        const uint32_t *ops, size_t op_count, const float *clears, size_t clear_count,
                        SglHandle depth, uint32_t depth_load, uint32_t depth_store) {
    if (!count || count > 4 || op_count != count * 2 || clear_count != count * 4) return 0;
    WGPURenderPassColorAttachment colors[4];
    for (size_t i = 0; i < count; ++i, ops += 2, clears += 4) {
        colors[i] = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
        colors[i].view = GPU(TextureView, views[i]);
        colors[i].loadOp = ops[0] ? WGPULoadOp_Load : WGPULoadOp_Clear;
        colors[i].storeOp = ops[1] ? WGPUStoreOp_Store : WGPUStoreOp_Discard;
        colors[i].clearValue = (WGPUColor){clears[0], clears[1], clears[2], clears[3]};
    }
    WGPURenderPassDepthStencilAttachment z = WGPU_RENDER_PASS_DEPTH_STENCIL_ATTACHMENT_INIT;
    z.view = GPU(TextureView, depth);
    z.depthLoadOp = depth_load ? WGPULoadOp_Load : WGPULoadOp_Clear;
    z.depthStoreOp = depth_store ? WGPUStoreOp_Store : WGPUStoreOp_Discard;
    z.depthClearValue = 1;
    WGPURenderPassDescriptor d = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
    d.colorAttachmentCount = count;
    d.colorAttachments = colors;
    d.depthStencilAttachment = depth ? &z : NULL;
    return HANDLE(wgpuCommandEncoderBeginRenderPass(GPU(CommandEncoder, encoder), &d));
}

void sgl_set_viewport(SglHandle pass, float x, float y, float w, float h, float min_depth, float max_depth) {
    wgpuRenderPassEncoderSetViewport(GPU(RenderPassEncoder, pass), x, y, w, h, min_depth, max_depth);
}

void sgl_set_scissor(SglHandle pass, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    wgpuRenderPassEncoderSetScissorRect(GPU(RenderPassEncoder, pass), x, y, w, h);
}

void sgl_draw_vertices(SglHandle pass, uint32_t first, uint32_t count) {
    wgpuRenderPassEncoderDraw(GPU(RenderPassEncoder, pass), count, 1, first, 0);
}

SglHandle sgl_begin(SglHandle encoder, SglHandle color, SglHandle depth, SglHandle resolve,
                    uint32_t load, uint32_t store, SglHandle query, uint32_t start, uint32_t end) {
    WGPURenderPassColorAttachment target = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
    target.view = GPU(TextureView, color);
    target.resolveTarget = GPU(TextureView, resolve);
    target.loadOp = load ? WGPULoadOp_Load : WGPULoadOp_Clear;
    target.storeOp = store ? WGPUStoreOp_Store : WGPUStoreOp_Discard;

    WGPURenderPassDepthStencilAttachment z = WGPU_RENDER_PASS_DEPTH_STENCIL_ATTACHMENT_INIT;
    z.view = GPU(TextureView, depth);
    z.depthLoadOp = target.loadOp;
    z.depthStoreOp = target.storeOp;
    z.depthClearValue = 1;

    WGPUPassTimestampWrites stamps = WGPU_PASS_TIMESTAMP_WRITES_INIT;
    stamps.querySet = GPU(QuerySet, query);
    stamps.beginningOfPassWriteIndex = start;
    stamps.endOfPassWriteIndex = end;
    WGPURenderPassDescriptor d = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
    d.colorAttachmentCount = 1;
    d.colorAttachments = &target;
    d.depthStencilAttachment = depth ? &z : NULL;
    d.timestampWrites = query ? &stamps : NULL;
    return HANDLE(wgpuCommandEncoderBeginRenderPass(GPU(CommandEncoder, encoder), &d));
}

void sgl_set_pipeline(SglHandle pass, SglHandle pipeline) {
    wgpuRenderPassEncoderSetPipeline(GPU(RenderPassEncoder, pass), GPU(RenderPipeline, pipeline));
}

void sgl_set_group(SglHandle pass, uint32_t slot, SglHandle group) {
    wgpuRenderPassEncoderSetBindGroup(GPU(RenderPassEncoder, pass), slot, GPU(BindGroup, group), 0, NULL);
}

void sgl_vertex(SglHandle pass, uint32_t slot, SglHandle buffer) {
    wgpuRenderPassEncoderSetVertexBuffer(GPU(RenderPassEncoder, pass), slot, GPU(Buffer, buffer), 0, WGPU_WHOLE_SIZE);
}

void sgl_index(SglHandle pass, SglHandle buffer) {
    wgpuRenderPassEncoderSetIndexBuffer(GPU(RenderPassEncoder, pass), GPU(Buffer, buffer),
                                        WGPUIndexFormat_Uint32, 0, WGPU_WHOLE_SIZE);
}

void sgl_draw(SglHandle pass, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first_instance) {
    WGPURenderPassEncoder p = GPU(RenderPassEncoder, pass);
    if (indexed) wgpuRenderPassEncoderDrawIndexed(p, count, instances, 0, 0, first_instance);
    else wgpuRenderPassEncoderDraw(p, count, instances, 0, first_instance);
}

void sgl_end(SglHandle pass) {
    wgpuRenderPassEncoderEnd(GPU(RenderPassEncoder, pass));
    wgpuRenderPassEncoderRelease(GPU(RenderPassEncoder, pass));
}

void sgl_release(uint32_t kind, SglHandle handle) {
    if (!handle) return;
    switch (kind) {
    case 1: wgpuBufferRelease(GPU(Buffer, handle)); break;
    case 2: wgpuSamplerRelease(GPU(Sampler, handle)); break;
    case 3: wgpuTextureViewRelease(GPU(TextureView, handle)); break;
    case 4: wgpuTextureRelease(GPU(Texture, handle)); break;
    case 5: wgpuShaderModuleRelease(GPU(ShaderModule, handle)); break;
    case 6: wgpuBindGroupLayoutRelease(GPU(BindGroupLayout, handle)); break;
    case 7: wgpuBindGroupRelease(GPU(BindGroup, handle)); break;
    case 9: wgpuComputePipelineRelease(GPU(ComputePipeline, handle)); break;
    case 8: wgpuRenderPipelineRelease(GPU(RenderPipeline, handle)); break;
    }
}

SglHandle sgl_compute_pipeline(SglHandle device, SglHandle shader, SglHandle l0, SglHandle l1,
                               const uint8_t *entry, size_t len, const uint8_t *data, size_t length) {
    WGPUComputePipelineDescriptor d = WGPU_COMPUTE_PIPELINE_DESCRIPTOR_INIT;
    WGPUConstantEntry constants[32];
    if (!len || !overrides(data, length, constants, &d.compute.constantCount)) return 0;
    WGPUBindGroupLayout groups[] = {GPU(BindGroupLayout, l0), GPU(BindGroupLayout, l1)};
    WGPUPipelineLayoutDescriptor layout = WGPU_PIPELINE_LAYOUT_DESCRIPTOR_INIT;
    layout.bindGroupLayoutCount = l1 ? 2 : 1;
    layout.bindGroupLayouts = groups;
    d.layout = wgpuDeviceCreatePipelineLayout(GPU(Device, device), &layout);
    d.compute.module = GPU(ShaderModule, shader);
    d.label = d.compute.entryPoint = (WGPUStringView){(const char *)entry, len};
    d.compute.constants = constants;
    WGPUComputePipeline result = wgpuDeviceCreateComputePipeline(GPU(Device, device), &d);
    wgpuPipelineLayoutRelease(d.layout);
    return HANDLE(result);
}

SglHandle sgl_begin_compute(SglHandle encoder, SglHandle query, uint32_t start, uint32_t end) {
    WGPUPassTimestampWrites timestamps = WGPU_PASS_TIMESTAMP_WRITES_INIT;
    timestamps.querySet = GPU(QuerySet, query);
    timestamps.beginningOfPassWriteIndex = start;
    timestamps.endOfPassWriteIndex = end;
    WGPUComputePassDescriptor d = WGPU_COMPUTE_PASS_DESCRIPTOR_INIT;
    d.timestampWrites = query ? &timestamps : NULL;
    return HANDLE(wgpuCommandEncoderBeginComputePass(GPU(CommandEncoder, encoder), &d));
}

void sgl_set_compute_pipeline(SglHandle pass, SglHandle pipeline) {
    wgpuComputePassEncoderSetPipeline(GPU(ComputePassEncoder, pass), GPU(ComputePipeline, pipeline));
}
void sgl_set_compute_group(SglHandle pass, uint32_t slot, SglHandle group) {
    wgpuComputePassEncoderSetBindGroup(GPU(ComputePassEncoder, pass), slot, GPU(BindGroup, group), 0, NULL);
}
void sgl_dispatch(SglHandle pass, uint32_t x, uint32_t y, uint32_t z) {
    wgpuComputePassEncoderDispatchWorkgroups(GPU(ComputePassEncoder, pass), x, y, z);
}
void sgl_dispatch_indirect(SglHandle pass, SglHandle buffer, uint64_t offset) {
    wgpuComputePassEncoderDispatchWorkgroupsIndirect(GPU(ComputePassEncoder, pass), GPU(Buffer, buffer), offset);
}
void sgl_end_compute(SglHandle pass) {
    wgpuComputePassEncoderEnd(GPU(ComputePassEncoder, pass));
    wgpuComputePassEncoderRelease(GPU(ComputePassEncoder, pass));
}
void sgl_copy_texture(SglHandle encoder, SglHandle src, uint32_t sm, uint32_t sl, SglHandle dst,
                      uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers) {
    if (!w || !h || !layers) return;
    WGPUTexelCopyTextureInfo from = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    WGPUTexelCopyTextureInfo to = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    from.texture = GPU(Texture, src);
    from.mipLevel = sm;
    from.origin.z = sl;
    to.texture = GPU(Texture, dst);
    to.mipLevel = dm;
    to.origin.z = dl;
    WGPUExtent3D size = {w, h, layers};
    wgpuCommandEncoderCopyTextureToTexture(GPU(CommandEncoder, encoder), &from, &to, &size);
}
void sgl_clear_buffer(SglHandle encoder, SglHandle buffer, uint64_t offset, uint64_t size) {
    if (!size) return;
    wgpuCommandEncoderClearBuffer(GPU(CommandEncoder, encoder), GPU(Buffer, buffer), offset,
                                  size == UINT64_MAX ? WGPU_WHOLE_SIZE : size);
}
