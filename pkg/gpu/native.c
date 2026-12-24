// SPDX-License-Identifier: MIT OR Apache-2.0
// Borrow host-owned wgpu-native handles. Errors use the host's device scopes.
#include "driver.h"
#include <webgpu/webgpu.h>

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
    default: return WGPUTextureFormat_Undefined;
    }
}

uint64_t sgl_limit(SglHandle device, uint32_t which) {
    WGPULimits limits = WGPU_LIMITS_INIT;
    if (wgpuDeviceGetLimits(GPU(Device, device), &limits) != WGPUStatus_Success) return 0;
    switch (which) {
    case 0: return limits.maxTextureDimension2D;
    case 1: return limits.maxBufferSize;
    case 2: return limits.maxStorageBufferBindingSize;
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
    WGPUTextureDescriptor d = WGPU_TEXTURE_DESCRIPTOR_INIT;
    d.size = (WGPUExtent3D){w, h, layers};
    d.format = texture_format(format);
    d.sampleCount = samples;
    d.usage = usage;
    return HANDLE(wgpuDeviceCreateTexture(GPU(Device, device), &d));
}

SglHandle sgl_view(SglHandle texture, uint32_t base, uint32_t layers) {
    WGPUTextureViewDescriptor d = WGPU_TEXTURE_VIEW_DESCRIPTOR_INIT;
    d.dimension = layers == 1 ? WGPUTextureViewDimension_2D : WGPUTextureViewDimension_2DArray;
    d.baseArrayLayer = base;
    d.arrayLayerCount = layers;
    return HANDLE(wgpuTextureCreateView(GPU(Texture, texture), &d));
}

void sgl_retain_view(SglHandle view) {
    wgpuTextureViewAddRef(GPU(TextureView, view));
}

SglHandle sgl_sampler(SglHandle device, uint32_t compare, uint32_t repeat, uint32_t anisotropy) {
    WGPUSamplerDescriptor d = WGPU_SAMPLER_DESCRIPTOR_INIT;
    d.minFilter = d.magFilter = WGPUFilterMode_Linear;
    if (compare) d.compare = WGPUCompareFunction_LessEqual;
    if (repeat) {
        d.addressModeU = d.addressModeV = WGPUAddressMode_Repeat;
        d.mipmapFilter = WGPUMipmapFilterMode_Linear;
    }
    d.maxAnisotropy = (uint16_t)anisotropy;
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

SglHandle sgl_layout(SglHandle device, const uint32_t *words, size_t count) {
    if (count % 3 || count / 3 > MAX_BINDINGS) return 0;
    WGPUBindGroupLayoutEntry entries[MAX_BINDINGS];
    for (size_t i = 0; i < count / 3; ++i, words += 3) {
        WGPUBindGroupLayoutEntry e = WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT;
        e.binding = words[0];
        e.visibility = words[1];
        switch (words[2]) {
        case 1: e.buffer.type = WGPUBufferBindingType_Uniform; break;
        case 2: e.buffer.type = WGPUBufferBindingType_ReadOnlyStorage; break;
        case 3: e.sampler.type = WGPUSamplerBindingType_Filtering; break;
        case 4: e.sampler.type = WGPUSamplerBindingType_Comparison; break;
        case 5: case 6: case 7:
            e.texture.sampleType = words[2] == 7 ? WGPUTextureSampleType_Depth : WGPUTextureSampleType_Float;
            e.texture.viewDimension = words[2] == 5 ? WGPUTextureViewDimension_2D : WGPUTextureViewDimension_2DArray;
            break;
        default: return 0;
        }
        entries[i] = e;
    }
    WGPUBindGroupLayoutDescriptor d = WGPU_BIND_GROUP_LAYOUT_DESCRIPTOR_INIT;
    d.entryCount = count / 3;
    d.entries = entries;
    return HANDLE(wgpuDeviceCreateBindGroupLayout(GPU(Device, device), &d));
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

SglHandle sgl_pipeline(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
                       const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                       uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
                       const uint8_t *override_name, size_t name_len,
                       const uint32_t *attribs, size_t count) {
    if (count % 6 || count / 6 > MAX_ATTRIBUTES) return 0;
    WGPUVertexAttribute attributes[MAX_ATTRIBUTES];
    WGPUVertexBufferLayout buffers[MAX_SLOTS];
    size_t slots = 0;
    for (size_t i = 0; i < count / 6; ++i, attribs += 6) {
        uint32_t slot = attribs[0];
        if (slot >= MAX_SLOTS || slot > slots) return 0;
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

    WGPUBlendState mix = WGPU_BLEND_STATE_INIT;
    if (blend == 1) {
        mix.color.srcFactor = WGPUBlendFactor_SrcAlpha;
        mix.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;
        mix.alpha.srcFactor = WGPUBlendFactor_Zero;
        mix.alpha.dstFactor = WGPUBlendFactor_One;
    } else if (blend == 2) {
        mix.color.srcFactor = mix.alpha.srcFactor = WGPUBlendFactor_One;
        mix.color.dstFactor = mix.alpha.dstFactor = WGPUBlendFactor_One;
    }
    WGPUColorTargetState color = WGPU_COLOR_TARGET_STATE_INIT;
    color.format = texture_format(format);
    color.blend = blend ? &mix : NULL;
    WGPUConstantEntry override = WGPU_CONSTANT_ENTRY_INIT;
    override.key = (WGPUStringView){(const char *)override_name, name_len};
    override.value = 1;
    WGPUFragmentState fragment = WGPU_FRAGMENT_STATE_INIT;
    fragment.module = GPU(ShaderModule, shader);
    fragment.entryPoint = (WGPUStringView){(const char *)fs, fs_len};
    fragment.constantCount = name_len ? 1 : 0;
    fragment.constants = &override;
    fragment.targetCount = 1;
    fragment.targets = &color;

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
    case 8: wgpuRenderPipelineRelease(GPU(RenderPipeline, handle)); break;
    }
}
