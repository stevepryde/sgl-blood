// SPDX-License-Identifier: MIT OR Apache-2.0
// Borrow host-owned wgpu-native handles. Errors use the host's device scopes.
#include "descriptors.h"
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
    case 18: return WGPUTextureFormat_RG11B10Ufloat;
    case 19: return WGPUTextureFormat_RGB10A2Unorm;
    case 20: return WGPUTextureFormat_RG32Uint;
    case 21: return WGPUTextureFormat_RGBA32Uint;
    case 22: return WGPUTextureFormat_Stencil8;
    case 23: return WGPUTextureFormat_Depth32FloatStencil8;
    case 24: return WGPUTextureFormat_BC7RGBAUnorm;
    case 25: return WGPUTextureFormat_BC7RGBAUnormSrgb;
    case 26: return WGPUTextureFormat_BC6HRGBUfloat;
    case 27: return WGPUTextureFormat_ETC2RGBA8Unorm;
    case 28: return WGPUTextureFormat_ASTC4x4Unorm;
    default: return WGPUTextureFormat_Undefined;
    }
}

uint64_t sgl_limit(SglHandle device, uint32_t which) {
    if (which == 3) return wgpuDeviceHasFeature(GPU(Device, device), (WGPUFeatureName)WGPUNativeFeature_TextureAdapterSpecificFormatFeatures) ||
        wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_RG11B10UfloatRenderable);
    if (which == 5) return wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_Float32Filterable);
    if (which == 9) return wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_ShaderF16);
    if (which == 10) return wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_TextureCompressionBC);
    if (which == 11) return wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_TextureCompressionETC2);
    if (which == 12) return wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_TextureCompressionASTC);
    if (which == 16) return wgpuDeviceHasFeature(GPU(Device, device), WGPUFeatureName_DepthClipControl);
    WGPULimits limits = WGPU_LIMITS_INIT;
    if (wgpuDeviceGetLimits(GPU(Device, device), &limits) != WGPUStatus_Success) return 0;
    switch (which) {
    case 6: return limits.maxSampledTexturesPerShaderStage;
    case 7: return limits.maxBindGroups;
    case 8: return limits.maxComputeWorkgroupsPerDimension;
    case 13: return limits.maxTextureDimension3D;
    case 14: return limits.maxTextureArrayLayers;
    case 15: return limits.maxColorAttachmentBytesPerSample;
    case 0: return limits.maxTextureDimension2D;
    case 1: return limits.maxBufferSize;
    case 2: return limits.maxStorageBufferBindingSize;
    case 4: return limits.maxStorageTexturesPerShaderStage;
    default: return 0;
    }
}

// Legacy wgpu-native cannot interleave a MetalFX pass. Limit 27 stays zero.
uint64_t sgl_metalfx_create(uint64_t device, uint32_t in_w, uint32_t in_h, uint32_t out_w, uint32_t out_h,
                            uint32_t color_fmt, uint32_t depth_fmt, uint32_t motion_fmt, uint32_t out_fmt) {
    (void)device; (void)in_w; (void)in_h; (void)out_w; (void)out_h;
    (void)color_fmt; (void)depth_fmt; (void)motion_fmt; (void)out_fmt;
    return 0;
}

uint32_t sgl_metalfx_encode(uint64_t encoder, uint64_t scaler, uint64_t color, uint64_t depth, uint64_t motion,
                            uint64_t out, float jitter_x, float jitter_y, float scale_x, float scale_y, uint32_t reset) {
    (void)encoder; (void)scaler; (void)color; (void)depth; (void)motion; (void)out;
    (void)jitter_x; (void)jitter_y; (void)scale_x; (void)scale_y; (void)reset;
    return 0;
}

SglHandle sgl_buffer(SglHandle device, uint64_t size, uint32_t usage) {
    WGPUBufferDescriptor d = WGPU_BUFFER_DESCRIPTOR_INIT;
    d.size = size;
    d.usage = usage;
    return HANDLE(wgpuDeviceCreateBuffer(GPU(Device, device), &d));
}

void sgl_write(SglHandle queue, SglHandle buffer, const uint8_t *bytes, size_t length) {
    if (!bytes || !length) return;
    wgpuQueueWriteBuffer(GPU(Queue, queue), GPU(Buffer, buffer), 0, bytes, length);
}

void sgl_rows(SglHandle queue, SglHandle buffer, const float (*data)[4], size_t rows) {
    if (!data || !rows || rows > SIZE_MAX / sizeof *data) return;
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
    if (format <= 4 || format == 24 || format == 25) {
        alternate = texture_format(format >= 24 ? format ^ 1 : ((format - 1) ^ 1) + 1);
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
    case 6: wgpuBindGroupLayoutAddRef(GPU(BindGroupLayout, handle)); break;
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
    sgl_write_texture_3d(queue, texture, x, y, layer, 0, w, h, 1, pitch, 0, data, length);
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
    if (!source && len) return 0;
    WGPUShaderSourceWGSL wgsl = WGPU_SHADER_SOURCE_WGSL_INIT;
    wgsl.code = (WGPUStringView){(const char *)source, len};
    WGPUShaderModuleDescriptor d = WGPU_SHADER_MODULE_DESCRIPTOR_INIT;
    d.nextInChain = &wgsl.chain;
    return HANDLE(wgpuDeviceCreateShaderModule(GPU(Device, device), &d));
}

// Counts are slice lengths in elements. Legacy layouts and groups use triples.
static SglHandle layout_entries(SglHandle device, const uint32_t *words, size_t count, size_t stride) {
    if ((!words && count) || count % stride || count / stride > MAX_LAYOUT_ENTRIES) return 0;
    WGPUBindGroupLayoutEntry entries[MAX_LAYOUT_ENTRIES];
    for (size_t i = 0; i < count / stride; ++i, words += stride) {
        WGPUBindGroupLayoutEntry e = WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT;
        e.binding = words[0];
        e.visibility = words[1];
        if (stride == 3 && words[2] > 7) return 0;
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
        case 16: case 17: case 18: case 19: case 20: case 21: case 22: case 23: case 29: {
            uint32_t k = words[2];
            e.texture.viewDimension = k == 16 ? WGPUTextureViewDimension_Cube :
                k == 17 ? WGPUTextureViewDimension_CubeArray : k == 18 || k == 21 || k == 29 ? WGPUTextureViewDimension_3D :
                k == 19 || k == 20 ? WGPUTextureViewDimension_2DArray : WGPUTextureViewDimension_2D;
            e.texture.sampleType = k == 19 || k == 22 || k == 29 ? WGPUTextureSampleType_UnfilterableFloat :
                k == 20 || k == 21 ? WGPUTextureSampleType_Uint : k == 23 ? WGPUTextureSampleType_Depth : WGPUTextureSampleType_Float;
            e.texture.multisampled = k == 22 || k == 23;
            break;
        }
        case 28:
            e.buffer.type = WGPUBufferBindingType_Uniform;
            e.buffer.hasDynamicOffset = 1;
            break;
        case 13: case 14: case 15: case 24: case 25: case 26: case 27:
            e.storageTexture.access = words[2] == 14 || words[2] == 26 ? WGPUStorageTextureAccess_ReadOnly :
                words[2] == 15 || words[2] == 27 ? WGPUStorageTextureAccess_ReadWrite : WGPUStorageTextureAccess_WriteOnly;
            e.storageTexture.format = texture_format(words[3]);
            e.storageTexture.viewDimension = words[2] == 24 ? WGPUTextureViewDimension_2DArray :
                words[2] > 24 ? WGPUTextureViewDimension_3D : WGPUTextureViewDimension_2D;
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
    if (!valid_layout(words, count)) return 0;
    return layout_entries(device, words, count, 4);
}

static SglHandle group_entries(SglHandle device, SglHandle layout, const uint64_t *words, size_t count, size_t stride) {
    if ((!words && count) || count % stride || count / stride > MAX_LAYOUT_ENTRIES) return 0;
    WGPUBindGroupEntry entries[MAX_LAYOUT_ENTRIES];
    for (size_t i = 0; i < count / stride; ++i, words += stride) {
        WGPUBindGroupEntry e = WGPU_BIND_GROUP_ENTRY_INIT;
        e.binding = (uint32_t)words[0];
        switch (words[1]) {
        case 1:
            e.buffer = GPU(Buffer, words[2]);
            if (stride == 5) {
                e.offset = words[3];
                e.size = words[4] ? words[4] : WGPU_WHOLE_SIZE;
            }
            break;
        case 2: e.sampler = GPU(Sampler, words[2]); break;
        case 3: e.textureView = GPU(TextureView, words[2]); break;
        default: return 0;
        }
        entries[i] = e;
    }
    WGPUBindGroupDescriptor d = WGPU_BIND_GROUP_DESCRIPTOR_INIT;
    d.layout = GPU(BindGroupLayout, layout);
    d.entryCount = count / stride;
    d.entries = entries;
    return HANDLE(wgpuDeviceCreateBindGroup(GPU(Device, device), &d));
}

SglHandle sgl_group(SglHandle device, SglHandle layout, const uint64_t *words, size_t count) {
    return group_entries(device, layout, words, count, 3);
}

SglHandle sgl_group_ex(SglHandle device, SglHandle layout, const uint64_t *words, size_t count) {
    if (!valid_group(words, count)) return 0;
    return group_entries(device, layout, words, count, 5);
}

static int constants_for(const uint8_t *data, size_t length, WGPUConstantEntry *entries, size_t *count, int strict) {
    Override parsed[32];
    if (!(strict ? strict_overrides : overrides)(data, length, parsed, count)) return 0;
    for (size_t i = 0; i < *count; ++i) {
        entries[i] = WGPU_CONSTANT_ENTRY_INIT;
        entries[i].key = (WGPUStringView){parsed[i].key, parsed[i].len};
        entries[i].value = parsed[i].value;
    }
    return 1;
}

static const WGPUCompareFunction comparisons[] = {
    WGPUCompareFunction_Undefined, WGPUCompareFunction_LessEqual, WGPUCompareFunction_GreaterEqual,
    WGPUCompareFunction_Greater, WGPUCompareFunction_Less, WGPUCompareFunction_Always, WGPUCompareFunction_Equal
};
static WGPUPipelineLayout make_layout(SglHandle device, const uint64_t *ids, size_t n) {
    WGPUBindGroupLayout groups[4];
    for (size_t i = 0; i < n; ++i) groups[i] = GPU(BindGroupLayout, ids[i]);
    WGPUPipelineLayoutDescriptor layout = WGPU_PIPELINE_LAYOUT_DESCRIPTOR_INIT;
    layout.bindGroupLayoutCount = n;
    layout.bindGroupLayouts = groups;
    return wgpuDeviceCreatePipelineLayout(GPU(Device, device), &layout);
}

static SglHandle pipeline(SglHandle device, SglHandle shader, const uint64_t *layouts, size_t layout_count, const uint32_t *state,
                          const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                          const uint32_t *targets, size_t n, uint32_t samples, uint32_t depth,
                          const WGPUConstantEntry *constants, size_t constant_count,
                          const uint32_t *attribs, size_t count) {
    if ((!vs && vs_len) || (!fs && fs_len) || (!targets && n) || (!attribs && count) ||
        (!layouts && layout_count) || (!constants && constant_count) || count % 6 || count / 6 > MAX_ATTRIBUTES) return 0;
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
        case 5: a.format = WGPUVertexFormat_Float32; break;
        case 6: a.format = WGPUVertexFormat_Uint32; break;
        default: return 0;
        }
        attributes[i] = a;
        ++buffers[slot].attributeCount;
    }

    WGPUBlendState mix[8];
    WGPUColorTargetState colors[8];
    for (size_t i = 0; i < n; ++i, targets += 3) {
        if (state && !targets[0]) {
            colors[i] = WGPU_COLOR_TARGET_STATE_INIT;
            colors[i].writeMask = 0;
            continue;
        }
        WGPUTextureFormat fmt = texture_format(targets[0]);
        uint32_t blend = targets[1];
        if (fmt == WGPUTextureFormat_Undefined || blend > (state ? 11u : 3u) || targets[2] > 15) return 0;
        mix[i] = WGPU_BLEND_STATE_INIT;
        mix[i].color.srcFactor = blend == 1 ? WGPUBlendFactor_SrcAlpha : WGPUBlendFactor_One;
        mix[i].color.dstFactor = blend == 2 ? WGPUBlendFactor_One : WGPUBlendFactor_OneMinusSrcAlpha;
        mix[i].alpha.srcFactor = blend == 1 ? WGPUBlendFactor_Zero : WGPUBlendFactor_One;
        mix[i].alpha.dstFactor = blend == 3 ? WGPUBlendFactor_OneMinusSrcAlpha : WGPUBlendFactor_One;
        if (blend >= 4) {
            static const WGPUBlendFactor factors[][4] = {
                {WGPUBlendFactor_SrcAlpha, WGPUBlendFactor_OneMinusSrcAlpha, WGPUBlendFactor_One, WGPUBlendFactor_OneMinusSrcAlpha},
                {WGPUBlendFactor_SrcAlpha, WGPUBlendFactor_One, WGPUBlendFactor_One, WGPUBlendFactor_OneMinusSrcAlpha},
                {WGPUBlendFactor_One, WGPUBlendFactor_OneMinusSrcAlpha, WGPUBlendFactor_One, WGPUBlendFactor_Zero},
                {WGPUBlendFactor_OneMinusDst, WGPUBlendFactor_One, WGPUBlendFactor_One, WGPUBlendFactor_Zero},
                {WGPUBlendFactor_One, WGPUBlendFactor_One, WGPUBlendFactor_One, WGPUBlendFactor_Zero},
                {WGPUBlendFactor_Constant, WGPUBlendFactor_OneMinusConstant, WGPUBlendFactor_Zero, WGPUBlendFactor_One},
                {WGPUBlendFactor_Zero, WGPUBlendFactor_SrcAlpha, WGPUBlendFactor_Zero, WGPUBlendFactor_SrcAlpha},
                {WGPUBlendFactor_Constant, WGPUBlendFactor_Zero, WGPUBlendFactor_Constant, WGPUBlendFactor_Zero},
            };
            const WGPUBlendFactor *f = factors[blend - 4];
            mix[i].color.srcFactor = f[0];
            mix[i].color.dstFactor = f[1];
            mix[i].alpha.srcFactor = f[2];
            mix[i].alpha.dstFactor = f[3];
        }
        colors[i] = WGPU_COLOR_TARGET_STATE_INIT;
        colors[i].format = fmt;
        colors[i].blend = blend ? &mix[i] : NULL;
        colors[i].writeMask = state || targets[2] ? targets[2] : WGPUColorWriteMask_All;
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
    WGPURenderPipelineDescriptor d = WGPU_RENDER_PIPELINE_DESCRIPTOR_INIT;
    if (state) {
        d.primitive.topology = state[1] ? WGPUPrimitiveTopology_TriangleStrip : WGPUPrimitiveTopology_TriangleList;
        d.primitive.cullMode = state[2] == 2 ? WGPUCullMode_Back : state[2] ? WGPUCullMode_Front : WGPUCullMode_None;
        d.primitive.frontFace = (state[3] & 1) ? WGPUFrontFace_CW : WGPUFrontFace_CCW;
        d.primitive.unclippedDepth = (state[3] & 2) != 0;
        z.format = texture_format(depth);
        z.depthWriteEnabled = state[5] ? WGPUOptionalBool_True : WGPUOptionalBool_False;
        z.depthCompare = comparisons[state[6]];
        memcpy(&z.depthBias, state + 7, 4);
        memcpy(&z.depthBiasSlopeScale, state + 8, 4);
        if (state[9]) {
            z.stencilFront.compare = state[9] == 1 ? WGPUCompareFunction_Always :
                state[9] == 2 ? WGPUCompareFunction_Equal : WGPUCompareFunction_NotEqual;
            z.stencilFront.passOp = state[9] == 1 ? WGPUStencilOperation_Replace : WGPUStencilOperation_Keep;
            z.stencilBack = z.stencilFront;
            z.stencilWriteMask = state[9] == 1 ? 0xff : 0;
        }
        d.vertex.constantCount = constant_count;
        d.vertex.constants = constants;
    }
    d.layout = make_layout(device, layouts, layout_count);
    if (!d.layout) return 0;
    d.label = fragment.entryPoint;
    d.vertex.module = fragment.module;
    d.vertex.entryPoint = (WGPUStringView){(const char *)vs, vs_len};
    d.vertex.bufferCount = slots;
    d.vertex.buffers = buffers;
    d.depthStencil = depth ? &z : NULL;
    d.multisample.count = samples;
    d.fragment = state && !fs_len ? NULL : &fragment;
    WGPURenderPipeline pipeline = wgpuDeviceCreateRenderPipeline(GPU(Device, device), &d);
    wgpuPipelineLayoutRelease(d.layout);
    return HANDLE(pipeline);
}

SglHandle sgl_pipeline(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
                       const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                       uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
                       const uint8_t *override_name, size_t name_len,
                       const uint32_t *attribs, size_t count) {
    if (!override_name && name_len) return 0;
    const uint32_t target[] = {format, blend, 0};
    WGPUConstantEntry entry = WGPU_CONSTANT_ENTRY_INIT;
    entry.key = (WGPUStringView){(const char *)override_name, name_len};
    entry.value = 1;
    return pipeline(device, shader, (uint64_t[]){layout0, layout1}, layout1 ? 2 : 1, NULL, vs, vs_len, fs, fs_len, target, 1,
                    samples, depth, &entry, name_len ? 1 : 0, attribs, count);
}

SglHandle sgl_pipeline_ex(SglHandle device, SglHandle shader, SglHandle layout0, SglHandle layout1,
                          const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                          const uint32_t *targets, size_t words, uint32_t samples, uint32_t depth,
                          const uint8_t *data, size_t length, const uint32_t *attribs, size_t count) {
    if (!words || words % 3 || words > 12) return 0;
    WGPUConstantEntry entries[32];
    size_t n;
    if (!constants_for(data, length, entries, &n, 0)) return 0;
    return pipeline(device, shader, (uint64_t[]){layout0, layout1}, layout1 ? 2 : 1, NULL, vs, vs_len, fs, fs_len, targets, words / 3,
                    samples, depth, entries, n, attribs, count);
}

SglHandle sgl_begin_mrt(SglHandle encoder, const SglHandle *views, size_t count,
                        const uint32_t *ops, size_t op_count, const float *clears, size_t clear_count,
                        SglHandle depth, uint32_t depth_load, uint32_t depth_store) {
    if (!views || !ops || !clears || !count || count > 4 || op_count != count * 2 || clear_count != count * 4) return 0;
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

void sgl_set_group_dynamic(uint64_t pass, uint32_t slot, uint64_t group, const uint32_t *offsets, size_t count) {
    if ((!offsets && count) || count > MAX_LAYOUT_ENTRIES) return;
    wgpuRenderPassEncoderSetBindGroup(GPU(RenderPassEncoder, pass), slot, GPU(BindGroup, group), count, offsets);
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
void sgl_draw_indexed(uint64_t pass, uint32_t count, uint32_t instances, uint32_t first_index, int32_t base_vertex, uint32_t first_instance) {
    wgpuRenderPassEncoderDrawIndexed(GPU(RenderPassEncoder, pass), count, instances, first_index, base_vertex, first_instance);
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

static uint64_t compute_pipeline(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *entry, size_t entry_len, const uint8_t *overrides, size_t overrides_len, int strict) {
    WGPUComputePipelineDescriptor d = WGPU_COMPUTE_PIPELINE_DESCRIPTOR_INIT;
    WGPUConstantEntry constants[32];
    if (!entry || !entry_len || (strict && (entry_len > 256 || !valid_layouts(layouts,layouts_len))) ||
        !constants_for(overrides,overrides_len,constants,&d.compute.constantCount,strict)) return 0;
    d.layout = make_layout(device,layouts,layouts_len);
    if (!d.layout) return 0;
    d.compute.module = GPU(ShaderModule,shader);
    d.label = d.compute.entryPoint = (WGPUStringView){(const char *)entry,entry_len};
    d.compute.constants = constants;
    WGPUComputePipeline result = wgpuDeviceCreateComputePipeline(GPU(Device,device),&d);
    wgpuPipelineLayoutRelease(d.layout);
    return HANDLE(result);
}

SglHandle sgl_compute_pipeline(SglHandle device, SglHandle shader, SglHandle l0, SglHandle l1,
                               const uint8_t *entry, size_t len, const uint8_t *data, size_t length) {
    return compute_pipeline(device, shader, (uint64_t[]){l0,l1}, l1 ? 2 : 1, entry, len, data, length, 0);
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
void sgl_set_compute_group_dynamic(uint64_t pass, uint32_t slot, uint64_t group, const uint32_t *offsets, size_t count) {
    if ((!offsets && count) || count > MAX_LAYOUT_ENTRIES) return;
    wgpuComputePassEncoderSetBindGroup(GPU(ComputePassEncoder, pass), slot, GPU(BindGroup, group), count, offsets);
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

uint64_t sgl_texture_3d(uint64_t device, uint32_t w, uint32_t h, uint32_t d, uint32_t mips, uint32_t format, uint32_t usage) {
    if (!w || !h || !d || !mips || !texture_format(format)) return 0;
    WGPUTextureDescriptor desc = WGPU_TEXTURE_DESCRIPTOR_INIT;
    desc.dimension = WGPUTextureDimension_3D;
    desc.size = (WGPUExtent3D){w,h,d};
    desc.format = texture_format(format);
    desc.mipLevelCount = mips;
    desc.usage = usage;
    return HANDLE(wgpuDeviceCreateTexture(GPU(Device,device), &desc));
}

uint64_t sgl_view_ex(uint64_t texture, uint32_t dim, uint32_t base_layer, uint32_t layers, uint32_t base_mip, uint32_t mips, uint32_t format, uint32_t aspect) {
    if (!valid_view(dim, base_layer, layers, mips, format, aspect)) return 0;
    static const WGPUTextureViewDimension dims[] = { WGPUTextureViewDimension_2D, WGPUTextureViewDimension_2DArray,
        WGPUTextureViewDimension_Cube, WGPUTextureViewDimension_CubeArray, WGPUTextureViewDimension_3D };
    WGPUTextureViewDescriptor desc = WGPU_TEXTURE_VIEW_DESCRIPTOR_INIT;
    desc.dimension = dims[dim-1];
    desc.baseArrayLayer = base_layer;
    desc.arrayLayerCount = layers;
    desc.baseMipLevel = base_mip;
    desc.mipLevelCount = mips;
    desc.format = texture_format(format);
    desc.aspect = aspect == 1 ? WGPUTextureAspect_DepthOnly : aspect == 2 ? WGPUTextureAspect_StencilOnly : WGPUTextureAspect_All;
    return HANDLE(wgpuTextureCreateView(GPU(Texture,texture), &desc));
}

static uint64_t make_sampler(uint64_t device, uint32_t mag, uint32_t min, uint32_t mip,
                             uint32_t compare, uint32_t u, uint32_t v, uint32_t w, uint32_t aniso) {
    static const WGPUAddressMode modes[] = { WGPUAddressMode_ClampToEdge, WGPUAddressMode_Repeat, WGPUAddressMode_MirrorRepeat };
    WGPUSamplerDescriptor d = WGPU_SAMPLER_DESCRIPTOR_INIT;
    d.magFilter = mag ? WGPUFilterMode_Linear : WGPUFilterMode_Nearest;
    d.minFilter = min ? WGPUFilterMode_Linear : WGPUFilterMode_Nearest;
    d.mipmapFilter = mip == 2 ? WGPUMipmapFilterMode_Linear : WGPUMipmapFilterMode_Nearest;
    if (!mip) d.lodMaxClamp = 0.25f;
    d.addressModeU = modes[u];
    d.addressModeV = modes[v];
    d.addressModeW = modes[w];
    d.compare = comparisons[compare];
    d.maxAnisotropy = (uint16_t)aniso;
    return HANDLE(wgpuDeviceCreateSampler(GPU(Device, device), &d));
}

uint64_t sgl_sampler_ex(uint64_t device, uint32_t linear, uint32_t mip_linear, uint32_t compare, uint32_t addr_u, uint32_t addr_v, uint32_t addr_w, uint32_t anisotropy) {
    if (!valid_sampler(linear,mip_linear,compare,addr_u,addr_v,addr_w,anisotropy)) return 0;
    return make_sampler(device,linear,linear,1+mip_linear,compare,addr_u,addr_v,addr_w,anisotropy);
}

uint64_t sgl_sampler_material(uint64_t device, uint32_t mag, uint32_t min, uint32_t mip, uint32_t addr_u, uint32_t addr_v, uint32_t anisotropy) {
    if (mag > 1 || min > 1 || mip > 2 || !valid_sampler(mag && min,mip == 2,0,addr_u,addr_v,0,anisotropy)) return 0;
    return make_sampler(device,mag,min,mip,0,addr_u,addr_v,0,anisotropy);
}

void sgl_write_texture_3d(uint64_t queue, uint64_t texture, uint32_t x, uint32_t y, uint32_t z, uint32_t mip, uint32_t w, uint32_t h, uint32_t d, uint32_t bytes_per_row, uint32_t rows_per_image, const uint8_t *data, size_t data_len) {
    if (!data || !w || !h || !d) return;
    WGPUTexelCopyTextureInfo dst = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    dst.texture = GPU(Texture,texture);
    dst.origin = (WGPUOrigin3D){x,y,z};
    dst.mipLevel = mip;
    WGPUTextureFormat format = wgpuTextureGetFormat(dst.texture);
    uint32_t code = 1;
    while (code <= 28 && texture_format(code) != format) ++code;
    if (!valid_upload(code,w,h,d,bytes_per_row,rows_per_image,data_len)) return;
    WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    layout.bytesPerRow = bytes_per_row;
    if (rows_per_image) layout.rowsPerImage = rows_per_image;
    WGPUExtent3D extent = {w,h,d};
    wgpuQueueWriteTexture(GPU(Queue,queue), &dst, data, data_len, &layout, &extent);
}

void sgl_write_offset(uint64_t queue, uint64_t buffer, uint64_t offset, const uint8_t *data, size_t data_len) {
    if (data && data_len) wgpuQueueWriteBuffer(GPU(Queue,queue),GPU(Buffer,buffer),offset,data,data_len);
}

void sgl_copy_buffer(uint64_t encoder, uint64_t src, uint64_t src_offset, uint64_t dst, uint64_t dst_offset, uint64_t size) {
    if (size) wgpuCommandEncoderCopyBufferToBuffer(GPU(CommandEncoder,encoder),GPU(Buffer,src),src_offset,GPU(Buffer,dst),dst_offset,size);
}

void sgl_copy_texture_to_buffer(uint64_t encoder, uint64_t src_tex, uint32_t mip, uint32_t layer, uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint64_t dst_buf, uint64_t offset, uint32_t bytes_per_row, uint32_t rows_per_image) {
    if (!w || !h) return;
    WGPUTexelCopyTextureInfo src = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    src.texture = GPU(Texture,src_tex);
    src.origin = (WGPUOrigin3D){x,y,layer};
    src.mipLevel = mip;
    WGPUTexelCopyBufferInfo dst = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
    dst.buffer = GPU(Buffer,dst_buf);
    dst.layout.offset = offset;
    dst.layout.bytesPerRow = bytes_per_row;
    if (rows_per_image) dst.layout.rowsPerImage = rows_per_image;
    WGPUExtent3D extent = {w,h,1};
    wgpuCommandEncoderCopyTextureToBuffer(GPU(CommandEncoder,encoder),&src,&dst,&extent);
}

void sgl_draw_indexed_indirect(uint64_t pass, uint64_t buffer, uint64_t offset) {
    wgpuRenderPassEncoderDrawIndexedIndirect(GPU(RenderPassEncoder,pass),GPU(Buffer,buffer),offset);
}

void sgl_draw_indirect(uint64_t pass, uint64_t buffer, uint64_t offset) {
    wgpuRenderPassEncoderDrawIndirect(GPU(RenderPassEncoder,pass),GPU(Buffer,buffer),offset);
}

void sgl_index_ex(uint64_t pass, uint64_t buffer, uint64_t offset, uint64_t size, uint32_t u32_indices) {
    wgpuRenderPassEncoderSetIndexBuffer(GPU(RenderPassEncoder,pass),GPU(Buffer,buffer),
        u32_indices ? WGPUIndexFormat_Uint32 : WGPUIndexFormat_Uint16,offset,size ? size : WGPU_WHOLE_SIZE);
}

void sgl_vertex_ex(uint64_t pass, uint32_t slot, uint64_t buffer, uint64_t offset, uint64_t size) {
    wgpuRenderPassEncoderSetVertexBuffer(GPU(RenderPassEncoder,pass),slot,GPU(Buffer,buffer),offset,size ? size : WGPU_WHOLE_SIZE);
}

void sgl_set_stencil_ref(uint64_t pass, uint32_t ref_val) {
    wgpuRenderPassEncoderSetStencilReference(GPU(RenderPassEncoder,pass),ref_val);
}

void sgl_set_blend_constant(uint64_t pass, float r, float g, float b, float a) {
    wgpuRenderPassEncoderSetBlendConstant(GPU(RenderPassEncoder,pass),&(WGPUColor){r,g,b,a});
}

uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *entry, size_t entry_len, const uint8_t *overrides, size_t overrides_len) {
    return compute_pipeline(device,shader,layouts,layouts_len,entry,entry_len,overrides,overrides_len,1);
}

uint64_t sgl_pipeline_3d(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len, const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len, const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len, const uint8_t *overrides, size_t overrides_len, const uint32_t *attribs, size_t attribs_len) {
    WGPUConstantEntry constants[32];
    size_t n;
    if ((!vs && vs_len) || (!fs && fs_len) || !valid_layouts(layouts,layouts_len) ||
        !valid_pipeline(vs_len,fs_len,targets,targets_len,state,state_len,attribs,attribs_len) ||
        !constants_for(overrides,overrides_len,constants,&n,1)) return 0;
    return pipeline(device,shader,layouts,layouts_len,state,vs,vs_len,fs,fs_len,targets,targets_len/3,
                    state[0],state[4],constants,n,attribs,attribs_len);
}

uint64_t sgl_begin_render_3d(uint64_t encoder, const uint64_t *views, size_t views_len, const uint64_t *resolves, size_t resolves_len, const uint32_t *ops, size_t ops_len, const float *clears, size_t clears_len, uint64_t depth_view, const uint32_t *depth_ops, size_t depth_ops_len, float depth_clear, uint32_t stencil_clear, uint64_t query, uint32_t start, uint32_t end) {
    if ((!resolves && resolves_len) || (!clears && clears_len) ||
        !valid_pass(views,views_len,resolves_len,ops,ops_len,clears_len,depth_view,depth_ops,depth_ops_len,depth_clear)) return 0;
    WGPURenderPassColorAttachment colors[8];
    for (size_t i = 0; i < views_len; ++i, ops += 2, clears += 4) {
        colors[i] = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
        if (!views[i]) continue;
        colors[i].view = GPU(TextureView,views[i]);
        if (resolves_len) colors[i].resolveTarget = GPU(TextureView,resolves[i]);
        colors[i].loadOp = ops[0] ? WGPULoadOp_Load : WGPULoadOp_Clear;
        colors[i].storeOp = ops[1] ? WGPUStoreOp_Store : WGPUStoreOp_Discard;
        colors[i].clearValue = (WGPUColor){clears[0],clears[1],clears[2],clears[3]};
    }
    WGPURenderPassDepthStencilAttachment z = WGPU_RENDER_PASS_DEPTH_STENCIL_ATTACHMENT_INIT;
    if (depth_view) {
        z.view = GPU(TextureView,depth_view);
        z.depthReadOnly = depth_ops[2];
        if (!z.depthReadOnly) {
            z.depthLoadOp = depth_ops[0] ? WGPULoadOp_Load : WGPULoadOp_Clear;
            z.depthStoreOp = depth_ops[1] ? WGPUStoreOp_Store : WGPUStoreOp_Discard;
            z.depthClearValue = depth_clear;
        }
        z.stencilReadOnly = depth_ops_len == 3 || depth_ops[5];
        if (!z.stencilReadOnly) {
            z.stencilLoadOp = depth_ops[3] ? WGPULoadOp_Load : WGPULoadOp_Clear;
            z.stencilStoreOp = depth_ops[4] ? WGPUStoreOp_Store : WGPUStoreOp_Discard;
            z.stencilClearValue = stencil_clear;
        }
    }
    WGPUPassTimestampWrites stamps = WGPU_PASS_TIMESTAMP_WRITES_INIT;
    stamps.querySet = GPU(QuerySet,query);
    stamps.beginningOfPassWriteIndex = start;
    stamps.endOfPassWriteIndex = end;
    WGPURenderPassDescriptor desc = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
    desc.colorAttachmentCount = views_len;
    desc.colorAttachments = colors;
    desc.depthStencilAttachment = depth_view ? &z : NULL;
    desc.timestampWrites = query ? &stamps : NULL;
    return HANDLE(wgpuCommandEncoderBeginRenderPass(GPU(CommandEncoder,encoder),&desc));
}


// Legacy wgpu-native advertises limit 18 = 0. Provide the link surface for
// renderers that also support the native wgpu 30 ray-query backend.
uint64_t sgl_blas_create(uint64_t device, const uint32_t *geometries, size_t words, uint32_t flags) {
    (void)device; (void)geometries; (void)words; (void)flags;
    return 0;
}
void sgl_blas_prepare_compact(uint64_t blas) { (void)blas; }
uint32_t sgl_blas_compact_status(uint64_t blas) { (void)blas; return 3; }
uint64_t sgl_blas_compact(uint64_t queue, uint64_t blas) { (void)queue; (void)blas; return 0; }
uint64_t sgl_tlas_create(uint64_t device, uint32_t count, uint32_t flags) {
    (void)device; (void)count; (void)flags;
    return 0;
}
void sgl_build_accel(uint64_t encoder, const uint64_t *handles, size_t count,
                     const uint32_t *counts, size_t counts_len, const uint64_t *words, size_t words_len,
                     uint64_t tlas, const uint64_t *instances, size_t instance_count,
                     const uint32_t *meta, size_t meta_len, const float *transforms, size_t transforms_len) {
    (void)encoder; (void)handles; (void)count; (void)counts; (void)counts_len; (void)words; (void)words_len;
    (void)tlas; (void)instances; (void)instance_count; (void)meta; (void)meta_len; (void)transforms; (void)transforms_len;
}
