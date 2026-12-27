// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct Vulkan 1.3 resources: limits, buffers, staging uploads, textures, views, samplers, layouts, groups.
#include "vk_internal.h"

typedef struct { VkFormat fmt; uint8_t bytes; VkImageAspectFlags aspect; } VkFmtInfo;
static const VkFmtInfo kFormats[29] = {
    {VK_FORMAT_UNDEFINED, 0, 0},
    {VK_FORMAT_R8G8B8A8_UNORM, 4, VK_IMAGE_ASPECT_COLOR_BIT},                 // 1 RGBA8
    {VK_FORMAT_R8G8B8A8_SRGB, 4, VK_IMAGE_ASPECT_COLOR_BIT},                  // 2 RGBA8 sRGB
    {VK_FORMAT_B8G8R8A8_UNORM, 4, VK_IMAGE_ASPECT_COLOR_BIT},                 // 3 BGRA8
    {VK_FORMAT_B8G8R8A8_SRGB, 4, VK_IMAGE_ASPECT_COLOR_BIT},                  // 4 BGRA8 sRGB
    {VK_FORMAT_R16G16B16A16_SFLOAT, 8, VK_IMAGE_ASPECT_COLOR_BIT},            // 5 RGBA16Float
    {VK_FORMAT_D32_SFLOAT, 4, VK_IMAGE_ASPECT_DEPTH_BIT},                     // 6 Depth32Float
    {VK_FORMAT_R8_UNORM, 1, VK_IMAGE_ASPECT_COLOR_BIT},                       // 7 R8Unorm
    {VK_FORMAT_R8G8_UINT, 2, VK_IMAGE_ASPECT_COLOR_BIT},                      // 8 RG8Uint
    {VK_FORMAT_R16_SFLOAT, 2, VK_IMAGE_ASPECT_COLOR_BIT},                     // 9 R16Float
    {VK_FORMAT_R32_SFLOAT, 4, VK_IMAGE_ASPECT_COLOR_BIT},                     // 10 R32Float
    {VK_FORMAT_R16G16_SFLOAT, 4, VK_IMAGE_ASPECT_COLOR_BIT},                  // 11 RG16Float
    {VK_FORMAT_R32G32_SFLOAT, 8, VK_IMAGE_ASPECT_COLOR_BIT},                  // 12 RG32Float
    {VK_FORMAT_R32G32B32A32_SFLOAT, 16, VK_IMAGE_ASPECT_COLOR_BIT},           // 13 RGBA32Float
    {VK_FORMAT_R32_UINT, 4, VK_IMAGE_ASPECT_COLOR_BIT},                       // 14 R32Uint
    {VK_FORMAT_R8G8_UNORM, 2, VK_IMAGE_ASPECT_COLOR_BIT},                     // 15 RG8Unorm
    {VK_FORMAT_R16_UINT, 2, VK_IMAGE_ASPECT_COLOR_BIT},                       // 16 R16Uint
    {VK_FORMAT_R8_UINT, 1, VK_IMAGE_ASPECT_COLOR_BIT},                        // 17 R8Uint
    {VK_FORMAT_B10G11R11_UFLOAT_PACK32, 4, VK_IMAGE_ASPECT_COLOR_BIT},        // 18 RG11B10Ufloat
    {VK_FORMAT_A2B10G10R10_UNORM_PACK32, 4, VK_IMAGE_ASPECT_COLOR_BIT},       // 19 RGB10A2Unorm
    {VK_FORMAT_R32G32_UINT, 8, VK_IMAGE_ASPECT_COLOR_BIT},                    // 20 RG32Uint
    {VK_FORMAT_R32G32B32A32_UINT, 16, VK_IMAGE_ASPECT_COLOR_BIT},             // 21 RGBA32Uint
    {VK_FORMAT_S8_UINT, 1, VK_IMAGE_ASPECT_STENCIL_BIT},                      // 22 Stencil8
    {VK_FORMAT_D32_SFLOAT_S8_UINT, 8, VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT}, // 23 D32S8
    {VK_FORMAT_BC7_UNORM_BLOCK, 16, VK_IMAGE_ASPECT_COLOR_BIT},               // 24 BC7 linear
    {VK_FORMAT_BC7_SRGB_BLOCK, 16, VK_IMAGE_ASPECT_COLOR_BIT},                // 25 BC7 sRGB
    {VK_FORMAT_BC6H_UFLOAT_BLOCK, 16, VK_IMAGE_ASPECT_COLOR_BIT},             // 26 BC6H unsigned
    {VK_FORMAT_ETC2_R8G8B8A8_UNORM_BLOCK, 16, VK_IMAGE_ASPECT_COLOR_BIT},     // 27 ETC2 RGBA8
    {VK_FORMAT_ASTC_4x4_UNORM_BLOCK, 16, VK_IMAGE_ASPECT_COLOR_BIT},          // 28 ASTC 4x4
};

VkFormat sgl_vk_format(uint32_t code) { return code <= 28 ? kFormats[code].fmt : VK_FORMAT_UNDEFINED; }
VkImageAspectFlags sgl_vk_format_aspect(uint32_t code) { return code <= 28 ? kFormats[code].aspect : 0; }
uint32_t sgl_vk_format_bytes(uint32_t code) { return code <= 28 ? kFormats[code].bytes : 0; }

VkCompareOp sgl_vk_compare(uint32_t code) {
    switch (code) {
        case 1: return VK_COMPARE_OP_LESS_OR_EQUAL;
        case 2: return VK_COMPARE_OP_GREATER_OR_EQUAL;
        case 3: return VK_COMPARE_OP_GREATER;
        case 4: return VK_COMPARE_OP_LESS;
        case 5: return VK_COMPARE_OP_ALWAYS;
        case 6: return VK_COMPARE_OP_EQUAL;
        default: return VK_COMPARE_OP_NEVER;
    }
}

uint64_t sgl_limit(uint64_t device, uint32_t which) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d) return 0;
    const VkPhysicalDeviceLimits *l = &d->props.limits;
    switch (which) {
        case 0: return l->maxImageDimension2D;
        case 1: return d->max_buffer_size;
        case 2: return l->maxStorageBufferRange;
        case 3: return 1;
        case 4: return l->maxPerStageDescriptorStorageImages;
        case 5: return d->has_float32_filter ? 1 : 0;
        case 6: return l->maxPerStageDescriptorSampledImages;
        case 7: return l->maxBoundDescriptorSets < VK_MAX_GROUPS ? l->maxBoundDescriptorSets : VK_MAX_GROUPS;
        case 8: return l->maxComputeWorkGroupCount[0] < 65535 ? l->maxComputeWorkGroupCount[0] : 65535;
        case 9: return d->has_f16 ? 1 : 0;
        case 10: return d->has_bc ? 1 : 0;
        case 11: return d->has_etc2 ? 1 : 0;
        case 12: return d->has_astc ? 1 : 0;
        case 13: return l->maxImageDimension3D;
        case 14: return l->maxImageArrayLayers;
        case 15: return 128;
        case 16: return d->has_depth_clamp ? 1 : 0;
        case 24: return d->has_subgroups ? 1 : 0;
        case 25: return d->has_multi_draw_indirect ? 1 : 0;
        case 26: return l->maxPushConstantsSize;
        case 27: return 0; // MetalFX is macOS-only
        case 28: return d->has_rg11b10_render ? 1 : 0;
        case 29: return d->cache != VK_NULL_HANDLE ? 1 : 0;
        case 30: return 2; // Native SPIR-V (//sgl:spv)
        default: return sgl_vk_rt_limits(d, which);
    }
}

static void destroy_buffer(void *p) {
    SglVkBuffer *b = (SglVkBuffer *)p;
    SglVkDevice *d = b->hdr.dev;
    if (b->mapped) d->vk.UnmapMemory(d->device, b->memory);
    if (b->buffer) d->vk.DestroyBuffer(d->device, b->buffer, NULL);
    if (b->memory) d->vk.FreeMemory(d->device, b->memory, NULL);
}

uint64_t sgl_buffer(uint64_t device, uint64_t size, uint32_t usage) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d || !size || size > d->max_buffer_size) return 0;
    SglVkBuffer *b = calloc(1, sizeof(*b));
    if (!b) return 0;
    sgl_vk_obj_init(&b->hdr, 1, d, destroy_buffer);
    b->size = size;
    b->usage = usage;

    // Enable broad Vulkan usage flags matching WebGPU usage bits + RT/transfer compatibility.
    VkBufferUsageFlags vu = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT |
                            VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | VK_BUFFER_USAGE_INDEX_BUFFER_BIT |
                            VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT |
                            VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT;
    if (d->has_hw_rt) {
        vu |= VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT |
              VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR;
    }
    VkBufferCreateInfo bci = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size,
        .usage = vu,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    if (d->vk.CreateBuffer(d->device, &bci, NULL, &b->buffer) != VK_SUCCESS) {
        free(b);
        return sgl_vk_fail(d, "vkCreateBuffer failed");
    }
    VkMemoryRequirements req;
    d->vk.GetBufferMemoryRequirements(d->device, b->buffer, &req);
    bool host_vis = (usage & 3u) != 0; // MAP_READ | MAP_WRITE
    VkMemoryPropertyFlags props = host_vis
        ? (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
        : VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
    uint32_t mt = sgl_vk_find_memory_type(d, req.memoryTypeBits, props);
    if (mt == UINT32_MAX && !host_vis) {
        mt = sgl_vk_find_memory_type(d, req.memoryTypeBits,
            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    }
    if (mt == UINT32_MAX) {
        d->vk.DestroyBuffer(d->device, b->buffer, NULL);
        free(b);
        return sgl_vk_fail(d, "no compatible buffer memory type");
    }
    VkMemoryAllocateFlagsInfo afi = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO,
        .flags = d->has_hw_rt ? VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT : 0,
    };
    VkMemoryAllocateInfo mai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .pNext = d->has_hw_rt ? &afi : NULL,
        .allocationSize = req.size,
        .memoryTypeIndex = mt,
    };
    if (d->vk.AllocateMemory(d->device, &mai, NULL, &b->memory) != VK_SUCCESS ||
        d->vk.BindBufferMemory(d->device, b->buffer, b->memory, 0) != VK_SUCCESS) {
        destroy_buffer(b);
        free(b);
        return sgl_vk_fail(d, "buffer memory allocation failed");
    }
    if (host_vis) {
        if (d->vk.MapMemory(d->device, b->memory, 0, size, 0, &b->mapped) != VK_SUCCESS) {
            destroy_buffer(b);
            free(b);
            return sgl_vk_fail(d, "buffer map failed");
        }
    }
    if (d->has_hw_rt) {
        VkBufferDeviceAddressInfo ai = {
            .sType = VK_STRUCTURE_TYPE_BUFFER_DEVICE_ADDRESS_INFO,
            .buffer = b->buffer,
        };
        b->device_addr = d->vk.GetBufferDeviceAddress(d->device, &ai);
    }
    return VK_HANDLE(b);
}

static bool retain_upload(SglVkQueue *q, void *obj) {
    if (q->upload_ref_count == q->upload_ref_cap) {
        size_t ncap = q->upload_ref_cap ? q->upload_ref_cap * 2 : 32;
        SglVkObj **nr = realloc(q->upload_refs, ncap * sizeof(*nr));
        if (!nr) {
            sgl_vk_fail(q->dev, "upload resource retention failed");
            return false;
        }
        q->upload_refs = nr;
        q->upload_ref_cap = ncap;
    }
    sgl_vk_retain_obj(obj);
    q->upload_refs[q->upload_ref_count++] = (SglVkObj *)obj;
    return true;
}

bool sgl_vk_begin_upload(SglVkQueue *q) {
    SglVkDevice *d = q->dev;
    if (!q->upload_cmd) {
        VkCommandBufferAllocateInfo ai = {
            .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            .commandPool = q->cmd_pool,
            .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            .commandBufferCount = 1,
        };
        if (d->vk.AllocateCommandBuffers(d->device, &ai, &q->upload_cmd) != VK_SUCCESS) {
            sgl_vk_fail(d, "upload command buffer alloc failed");
            return false;
        }
        VkCommandBufferBeginInfo bi = {
            .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        if (d->vk.BeginCommandBuffer(q->upload_cmd, &bi) != VK_SUCCESS) {
            d->vk.FreeCommandBuffers(d->device, q->cmd_pool, 1, &q->upload_cmd);
            q->upload_cmd = VK_NULL_HANDLE;
            sgl_vk_fail(d, "upload command buffer begin failed");
            return false;
        }
    }
    return true;
}

static uint8_t *stage_upload(SglVkQueue *q, uint64_t bytes, VkBuffer *out_buf, uint64_t *out_off) {
    SglVkDevice *d = q->dev;
    if (!sgl_vk_begin_upload(q)) return NULL;
    SglVkUploadPage *p = q->current_page;
    if (!p || bytes > p->capacity - p->used) {
        p = NULL;
        for (SglVkUploadPage *c = q->pages; c; c = c->next) {
            if (c->owner_fence == VK_NULL_HANDLE && c->capacity >= bytes) {
                p = c;
                break;
            }
            if (c->owner_fence && c->owner_fence != (VkFence)(uintptr_t)1 &&
                d->vk.GetFenceStatus(d->device, c->owner_fence) == VK_SUCCESS && c->capacity >= bytes) {
                c->owner_fence = VK_NULL_HANDLE;
                p = c;
                break;
            }
        }
        if (!p) {
            uint64_t cap = (bytes + 255ULL) & ~255ULL;
            if (cap < 1024 * 1024) cap = 1024 * 1024;
            p = calloc(1, sizeof(*p));
            if (!p) return NULL;
            VkBufferCreateInfo bci = {
                .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
                .size = cap,
                .usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
                .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
            };
            if (d->vk.CreateBuffer(d->device, &bci, NULL, &p->buffer) != VK_SUCCESS) { free(p); return NULL; }
            VkMemoryRequirements req;
            d->vk.GetBufferMemoryRequirements(d->device, p->buffer, &req);
            uint32_t mt = sgl_vk_find_memory_type(
                d, req.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
            VkMemoryAllocateInfo mai = {
                .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                .allocationSize = req.size,
                .memoryTypeIndex = mt,
            };
            if (mt == UINT32_MAX || d->vk.AllocateMemory(d->device, &mai, NULL, &p->memory) != VK_SUCCESS ||
                d->vk.BindBufferMemory(d->device, p->buffer, p->memory, 0) != VK_SUCCESS ||
                d->vk.MapMemory(d->device, p->memory, 0, cap, 0, (void **)&p->mapped) != VK_SUCCESS) {
                if (p->buffer) d->vk.DestroyBuffer(d->device, p->buffer, NULL);
                if (p->memory) d->vk.FreeMemory(d->device, p->memory, NULL);
                free(p);
                return NULL;
            }
            p->capacity = cap;
            p->next = q->pages;
            q->pages = p;
        }
        p->used = 0;
        p->owner_fence = (VkFence)(uintptr_t)1; // In use by active upload_cmd
        q->current_page = p;
    }
    *out_buf = p->buffer;
    *out_off = p->used;
    uint8_t *ptr = p->mapped + p->used;
    p->used += (bytes + 255ULL) & ~255ULL;
    return ptr;
}

void sgl_write_offset(uint64_t queue, uint64_t buffer, uint64_t offset, const uint8_t *data, size_t len) {
    SglVkQueue *q = VK_OBJ(SglVkQueue, queue);
    SglVkBuffer *dst = VK_OBJ(SglVkBuffer, buffer);
    if (!q || !dst || !data || !len || offset > dst->size || len > dst->size - offset) return;
    VkBuffer src_buf = VK_NULL_HANDLE;
    uint64_t src_off = 0;
    uint8_t *dst_ptr = stage_upload(q, len, &src_buf, &src_off);
    if (!dst_ptr || !retain_upload(q, dst)) return;
    memcpy(dst_ptr, data, len);
    VkBufferCopy region = {.srcOffset = src_off, .dstOffset = offset, .size = len};
    q->dev->vk.CmdCopyBuffer(q->upload_cmd, src_buf, dst->buffer, 1, &region);
}

void sgl_write(uint64_t q, uint64_t b, const uint8_t *data, size_t len) { sgl_write_offset(q, b, 0, data, len); }

void sgl_rows(uint64_t q, uint64_t b, const float (*data)[4], size_t rows) {
    if (rows <= SIZE_MAX / sizeof(*data)) sgl_write(q, b, (const uint8_t *)data, rows * sizeof(*data));
}

static void destroy_texture(void *p) {
    SglVkTexture *t = (SglVkTexture *)p;
    SglVkDevice *d = t->hdr.dev;
    if (t->owned_image && t->image) d->vk.DestroyImage(d->device, t->image, NULL);
    if (t->memory) d->vk.FreeMemory(d->device, t->memory, NULL);
}

static uint64_t create_texture(uint64_t device, uint32_t w, uint32_t h, uint32_t d_or_layers,
                               uint32_t mips, uint32_t fmt, uint32_t samples, uint32_t usage, bool is_3d) {
    SglVkDevice *dev = VK_OBJ(SglVkDevice, device);
    VkFormat vf = sgl_vk_format(fmt);
    if (!dev || !w || !h || !d_or_layers || !mips || vf == VK_FORMAT_UNDEFINED) return 0;
    if (samples != 1 && samples != 4) return 0;
    if (samples > 1 && (d_or_layers > 1 || mips > 1 || is_3d)) return 0;

    VkImageUsageFlags iu = VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    if (usage & 4u) iu |= VK_IMAGE_USAGE_SAMPLED_BIT;
    if (usage & 8u) iu |= VK_IMAGE_USAGE_STORAGE_BIT;
    if (usage & 16u) {
        iu |= (fmt == 6 || fmt == 22 || fmt == 23)
            ? VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT
            : VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    }
    // Always allow sampling on non-compressed or render targets if format supports it.
    if (!iu) iu = VK_IMAGE_USAGE_SAMPLED_BIT;

    VkImageCreateFlags flags = 0;
    if (!is_3d && d_or_layers >= 6 && w == h) flags |= VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT;
    if (fmt == 1 || fmt == 2 || fmt == 3 || fmt == 4 || fmt == 24 || fmt == 25)
        flags |= VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT;

    SglVkTexture *t = calloc(1, sizeof(*t));
    if (!t) return 0;
    sgl_vk_obj_init(&t->hdr, 4, dev, destroy_texture);
    t->width = w;
    t->height = h;
    t->depth = is_3d ? d_or_layers : 1;
    t->layers = is_3d ? 1 : d_or_layers;
    t->mips = mips;
    t->format = fmt;
    t->samples = samples;
    t->usage = usage;
    t->vk_format = vf;
    t->full_aspect = sgl_vk_format_aspect(fmt);
    t->is_3d = is_3d;
    t->owned_image = true;

    VkImageCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .flags = flags,
        .imageType = is_3d ? VK_IMAGE_TYPE_3D : VK_IMAGE_TYPE_2D,
        .format = vf,
        .extent = {w, h, t->depth},
        .mipLevels = mips,
        .arrayLayers = t->layers,
        .samples = samples == 4 ? VK_SAMPLE_COUNT_4_BIT : VK_SAMPLE_COUNT_1_BIT,
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = iu,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    if (dev->vk.CreateImage(dev->device, &ici, NULL, &t->image) != VK_SUCCESS) {
        free(t);
        return sgl_vk_fail(dev, "vkCreateImage failed");
    }
    VkMemoryRequirements req;
    dev->vk.GetImageMemoryRequirements(dev->device, t->image, &req);
    uint32_t mt = sgl_vk_find_memory_type(dev, req.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    if (mt == UINT32_MAX) mt = sgl_vk_find_memory_type(dev, req.memoryTypeBits, 0);
    VkMemoryAllocateInfo mai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = req.size,
        .memoryTypeIndex = mt,
    };
    if (mt == UINT32_MAX || dev->vk.AllocateMemory(dev->device, &mai, NULL, &t->memory) != VK_SUCCESS ||
        dev->vk.BindImageMemory(dev->device, t->image, t->memory, 0) != VK_SUCCESS) {
        destroy_texture(t);
        free(t);
        return sgl_vk_fail(dev, "image memory allocation failed");
    }
    // A pass may sample an image before it has ever been written. Establish
    // its descriptor layout on the queue, independently of droppable encoders.
    // Storage and sampled views of different mips can be bound together.
    if (usage & 8u) t->layout = VK_IMAGE_LAYOUT_GENERAL;
    else if (usage & 4u) t->layout = (t->full_aspect != VK_IMAGE_ASPECT_COLOR_BIT && (usage & 16u))
        ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL : VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    else if (usage & 16u) t->layout = t->full_aspect == VK_IMAGE_ASPECT_COLOR_BIT
        ? VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL : VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
    else t->layout = VK_IMAGE_LAYOUT_GENERAL;
    if (!sgl_vk_begin_upload(dev->queue) || !retain_upload(dev->queue, t)) {
        sgl_vk_release_obj(t);
        return 0;
    }
    sgl_vk_transition_image(dev, dev->queue->upload_cmd, t, VK_IMAGE_LAYOUT_UNDEFINED, t->layout);
    return VK_HANDLE(t);
}

uint64_t sgl_texture(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t fmt, uint32_t samples, uint32_t usage) {
    return create_texture(d, w, h, layers, 1, fmt, samples, usage, false);
}
uint64_t sgl_texture_ex(uint64_t d, uint32_t w, uint32_t h, uint32_t layers, uint32_t mips, uint32_t fmt, uint32_t samples, uint32_t usage) {
    return create_texture(d, w, h, layers, mips, fmt, samples, usage, false);
}
uint64_t sgl_texture_3d(uint64_t d, uint32_t w, uint32_t h, uint32_t depth, uint32_t mips, uint32_t fmt, uint32_t usage) {
    return create_texture(d, w, h, depth, mips, fmt, 1, usage, true);
}

void sgl_write_texture_3d(uint64_t queue, uint64_t texture, uint32_t x, uint32_t y, uint32_t z, uint32_t mip,
                          uint32_t w, uint32_t h, uint32_t d, uint32_t pitch, uint32_t rows,
                          const uint8_t *data, size_t len) {
    SglVkQueue *q = VK_OBJ(SglVkQueue, queue);
    SglVkTexture *t = VK_OBJ(SglVkTexture, texture);
    if (!q || !t || !data || mip >= t->mips) return;
    // Reject combined depth/stencil direct uploads (matches WebGPU/Metal contract).
    if (t->format == 6 || t->format == 22 || t->format == 23) return;
    if (!valid_upload(t->format, w, h, d, pitch, rows, len)) return;

    uint32_t mw = t->width >> mip; if (!mw) mw = 1;
    uint32_t mh = t->height >> mip; if (!mh) mh = 1;
    uint32_t md = t->is_3d ? (t->depth >> mip) : t->layers; if (!md) md = 1;
    uint32_t block = t->format >= 24 ? 4u : 1u;
    if (x >= mw || y >= mh || z >= md || (x % block) || (y % block)) return;
    uint32_t cw = w < (mw - x) ? w : (mw - x);
    uint32_t ch = h < (mh - y) ? h : (mh - y);
    if (z + d > md) return;

    uint32_t bpp = sgl_vk_format_bytes(t->format);
    uint32_t row_blocks = (w + block - 1) / block;
    uint32_t col_blocks = (h + block - 1) / block;
    uint32_t packed_row = row_blocks * bpp;
    uint64_t slice_bytes = (uint64_t)packed_row * col_blocks;
    uint64_t total_bytes = slice_bytes * d;

    VkBuffer src_buf = VK_NULL_HANDLE;
    uint64_t src_off = 0;
    uint8_t *dst_ptr = stage_upload(q, total_bytes, &src_buf, &src_off);
    if (!dst_ptr || !retain_upload(q, t)) return;

    uint32_t src_rows = rows ? rows : col_blocks;
    for (uint32_t zi = 0; zi < d; ++zi) {
        const uint8_t *s_slice = data + (size_t)zi * src_rows * pitch;
        uint8_t *d_slice = dst_ptr + (size_t)zi * slice_bytes;
        for (uint32_t r = 0; r < col_blocks; ++r) {
            memcpy(d_slice + (size_t)r * packed_row, s_slice + (size_t)r * pitch, packed_row);
        }
    }

    sgl_vk_transition_image(q->dev, q->upload_cmd, t, t->layout, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
    VkBufferImageCopy region = {
        .bufferOffset = src_off,
        .bufferRowLength = row_blocks * block,
        .bufferImageHeight = col_blocks * block,
        .imageSubresource = {
            .aspectMask = t->full_aspect,
            .mipLevel = mip,
            .baseArrayLayer = t->is_3d ? 0 : z,
            .layerCount = t->is_3d ? 1 : d,
        },
        .imageOffset = {(int32_t)x, (int32_t)y, t->is_3d ? (int32_t)z : 0},
        .imageExtent = {cw, ch, t->is_3d ? d : 1},
    };
    q->dev->vk.CmdCopyBufferToImage(q->upload_cmd, src_buf, t->image,
                                    VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
    sgl_vk_transition_image(q->dev, q->upload_cmd, t, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, t->layout);
}

void sgl_write_texture(uint64_t q, uint64_t tex, uint32_t x, uint32_t y, uint32_t layer,
                       uint32_t w, uint32_t h, uint32_t pitch, const uint8_t *data, size_t len) {
    sgl_write_texture_3d(q, tex, x, y, layer, 0, w, h, 1, pitch, h, data, len);
}

static void destroy_view(void *p) {
    SglVkView *v = (SglVkView *)p;
    if (v->view) v->hdr.dev->vk.DestroyImageView(v->hdr.dev->device, v->view, NULL);
    if (v->texture) sgl_vk_release_obj(v->texture);
}

uint64_t sgl_view_ex(uint64_t texture, uint32_t dim, uint32_t base_layer, uint32_t layers,
                     uint32_t base_mip, uint32_t mips, uint32_t format, uint32_t aspect) {
    SglVkTexture *t = VK_OBJ(SglVkTexture, texture);
    if (!t || !valid_view(dim, base_layer, layers, mips, format, aspect)) return 0;
    if (base_mip + mips > t->mips) return 0;
    if (!t->is_3d && base_layer + layers > t->layers) return 0;
    uint32_t eff_fmt = format ? format : t->format;
    VkFormat vf = sgl_vk_format(eff_fmt);
    if (vf == VK_FORMAT_UNDEFINED) return 0;
    VkImageAspectFlags va = t->full_aspect;
    if (aspect == 1) va = VK_IMAGE_ASPECT_DEPTH_BIT;
    else if (aspect == 2) va = VK_IMAGE_ASPECT_STENCIL_BIT;

    VkImageViewType vt = VK_IMAGE_VIEW_TYPE_2D;
    if (dim == 2) vt = VK_IMAGE_VIEW_TYPE_2D_ARRAY;
    else if (dim == 3) vt = VK_IMAGE_VIEW_TYPE_CUBE;
    else if (dim == 4) vt = VK_IMAGE_VIEW_TYPE_CUBE_ARRAY;
    else if (dim == 5) vt = VK_IMAGE_VIEW_TYPE_3D;

    SglVkView *v = calloc(1, sizeof(*v));
    if (!v) return 0;
    sgl_vk_obj_init(&v->hdr, 3, t->hdr.dev, destroy_view);
    sgl_vk_retain_obj(t);
    v->texture = t;
    v->dim = dim;
    v->base_layer = base_layer;
    v->layers = layers;
    v->base_mip = base_mip;
    v->mips = mips;
    v->format = eff_fmt;
    v->aspect = aspect;
    v->vk_format = vf;
    v->vk_aspect = va;

    VkImageViewCreateInfo ci = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = t->image,
        .viewType = vt,
        .format = vf,
        .subresourceRange = {
            .aspectMask = va,
            .baseMipLevel = base_mip,
            .levelCount = mips,
            .baseArrayLayer = base_layer,
            .layerCount = layers,
        },
    };
    if (t->hdr.dev->vk.CreateImageView(t->hdr.dev->device, &ci, NULL, &v->view) != VK_SUCCESS) {
        sgl_vk_release_obj(v);
        return sgl_vk_fail(t->hdr.dev, "vkCreateImageView failed");
    }
    return VK_HANDLE(v);
}

uint64_t sgl_view(uint64_t tex, uint32_t base, uint32_t layers) {
    SglVkTexture *t = VK_OBJ(SglVkTexture, tex);
    if (!t) return 0;
    if (layers == 0) return sgl_view_ex(tex, 2, base, 1, 0, t->mips, 0, 0);
    return sgl_view_ex(tex, layers > 1 ? 2 : 1, base, layers, 0, t->mips, 0, 0);
}

uint64_t sgl_view_mip(uint64_t tex, uint32_t base_layer, uint32_t layers, uint32_t base_mip, uint32_t mips, uint32_t fmt) {
    return sgl_view_ex(tex, layers == 0 ? 2 : (layers > 1 ? 2 : 1), base_layer, layers ? layers : 1, base_mip, mips, fmt, 0);
}

static void destroy_sampler(void *p) {
    SglVkSampler *s = (SglVkSampler *)p;
    if (s->sampler) s->hdr.dev->vk.DestroySampler(s->hdr.dev->device, s->sampler, NULL);
}

static VkSamplerAddressMode vk_addr(uint32_t a) {
    return a == 1 ? VK_SAMPLER_ADDRESS_MODE_REPEAT
         : a == 2 ? VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT
                  : VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
}

static uint64_t create_sampler_full(uint64_t device, VkFilter mag, VkFilter min, VkSamplerMipmapMode mip,
                                    float max_lod, uint32_t compare, uint32_t u, uint32_t v, uint32_t w, uint32_t aniso) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d) return 0;
    SglVkSampler *s = calloc(1, sizeof(*s));
    if (!s) return 0;
    sgl_vk_obj_init(&s->hdr, 2, d, destroy_sampler);
    float max_a = d->props.limits.maxSamplerAnisotropy;
    float req_a = (float)(aniso ? aniso : 1);
    if (req_a > max_a) req_a = max_a;
    VkSamplerCreateInfo ci = {
        .sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
        .magFilter = mag,
        .minFilter = min,
        .mipmapMode = mip,
        .addressModeU = vk_addr(u),
        .addressModeV = vk_addr(v),
        .addressModeW = vk_addr(w),
        .anisotropyEnable = (d->has_anisotropy && aniso > 1) ? VK_TRUE : VK_FALSE,
        .maxAnisotropy = req_a,
        .compareEnable = compare != 0 ? VK_TRUE : VK_FALSE,
        .compareOp = compare ? sgl_vk_compare(compare) : VK_COMPARE_OP_NEVER,
        .minLod = 0.0f,
        .maxLod = max_lod,
    };
    if (d->vk.CreateSampler(d->device, &ci, NULL, &s->sampler) != VK_SUCCESS) {
        free(s);
        return sgl_vk_fail(d, "vkCreateSampler failed");
    }
    return VK_HANDLE(s);
}

uint64_t sgl_sampler_ex(uint64_t d, uint32_t linear, uint32_t mip_linear, uint32_t compare,
                        uint32_t u, uint32_t v, uint32_t w, uint32_t aniso) {
    if (!valid_sampler(linear, mip_linear, compare, u, v, w, aniso)) return 0;
    VkFilter f = linear ? VK_FILTER_LINEAR : VK_FILTER_NEAREST;
    VkSamplerMipmapMode m = mip_linear ? VK_SAMPLER_MIPMAP_MODE_LINEAR : VK_SAMPLER_MIPMAP_MODE_NEAREST;
    return create_sampler_full(d, f, f, m, VK_LOD_CLAMP_NONE, compare, u, v, w, aniso);
}

uint64_t sgl_sampler_filter(uint64_t d, uint32_t linear, uint32_t compare, uint32_t repeat, uint32_t aniso) {
    return sgl_sampler_ex(d, linear, repeat ? 1 : 0, compare ? 1 : 0, repeat ? 1 : 0, repeat ? 1 : 0, repeat ? 1 : 0,
                          aniso ? aniso : 1);
}

uint64_t sgl_sampler(uint64_t d, uint32_t compare, uint32_t repeat, uint32_t aniso) {
    return sgl_sampler_filter(d, 1, compare, repeat, aniso);
}

uint64_t sgl_sampler_material(uint64_t d, uint32_t mag, uint32_t min, uint32_t mip, uint32_t u, uint32_t v, uint32_t aniso) {
    if (mag > 1 || min > 1 || mip > 2 || u > 2 || v > 2 || !aniso || aniso > 16) return 0;
    return create_sampler_full(d, mag ? VK_FILTER_LINEAR : VK_FILTER_NEAREST,
                               min ? VK_FILTER_LINEAR : VK_FILTER_NEAREST,
                               mip == 2 ? VK_SAMPLER_MIPMAP_MODE_LINEAR : VK_SAMPLER_MIPMAP_MODE_NEAREST,
                               mip == 0 ? 0.0f : VK_LOD_CLAMP_NONE, 0, u, v, 0, aniso);
}

static void destroy_shader(void *p) {
    SglVkShader *s = (SglVkShader *)p;
    free(s->source);
}

uint64_t sgl_shader(uint64_t device, const uint8_t *source, size_t len) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d || !source || !len) return 0;
    SglVkShader *s = calloc(1, sizeof(*s));
    if (!s) return 0;
    sgl_vk_obj_init(&s->hdr, 5, d, destroy_shader);
    s->source = malloc(len);
    if (!s->source) { free(s); return 0; }
    memcpy(s->source, source, len);
    s->length = len;
    if (len >= 9 && !memcmp(source, "//sgl:spv", 9)) s->language = SGL_VK_SPV;
    else if (len >= 4 && source[0] == 0x03 && source[1] == 0x02 && source[2] == 0x23 && source[3] == 0x07)
        s->language = SGL_VK_SPV;
    else if (len >= 11 && !memcmp(source, "//sgl:slang", 11)) s->language = SGL_VK_SLANG;
    else s->language = SGL_VK_WGSL;
    return VK_HANDLE(s);
}

static VkDescriptorType layout_desc_type(uint32_t kind) {
    switch (kind) {
        case 1: return VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
        case 28: return VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC;
        case 2: case 8: return VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
        case 3: case 4: case 9: return VK_DESCRIPTOR_TYPE_SAMPLER;
        case 13: case 14: case 15: case 24: case 25: case 26: case 27:
            return VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
        case 30: return VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR;
        default: return VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
    }
}

static VkShaderStageFlags vk_stages(uint32_t vis) {
    VkShaderStageFlags s = 0;
    if (vis & 1u) s |= VK_SHADER_STAGE_VERTEX_BIT;
    if (vis & 2u) s |= VK_SHADER_STAGE_FRAGMENT_BIT;
    if (vis & 4u) s |= VK_SHADER_STAGE_COMPUTE_BIT;
    return s;
}

static void destroy_layout(void *p) {
    SglVkLayout *l = (SglVkLayout *)p;
    if (l->dsl) l->hdr.dev->vk.DestroyDescriptorSetLayout(l->hdr.dev->device, l->dsl, NULL);
}

uint64_t sgl_layout_ex(uint64_t device, const uint32_t *words, size_t n) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d || !valid_layout(words, n)) return 0;
    SglVkLayout *l = calloc(1, sizeof(*l));
    if (!l) return 0;
    sgl_vk_obj_init(&l->hdr, 6, d, destroy_layout);
    size_t count = n / 4;
    VkDescriptorSetLayoutBinding bindings[VK_MAX_ENTRIES];
    for (size_t i = 0; i < count; ++i) {
        uint32_t idx = words[i * 4];
        uint32_t vis = words[i * 4 + 1];
        uint32_t kind = words[i * 4 + 2];
        uint32_t fmt = words[i * 4 + 3];
        VkDescriptorType dt = layout_desc_type(kind);
        l->entries[i] = (SglVkEntry){
            .binding = idx, .format = fmt, .array_count = 1,
            .visibility = (uint8_t)vis, .kind = (uint8_t)kind,
            .desc_type = dt, .is_dynamic = (kind == 28),
        };
        if (kind == 28) l->dynamics++;
        bindings[i] = (VkDescriptorSetLayoutBinding){
            .binding = idx,
            .descriptorType = dt,
            .descriptorCount = 1,
            .stageFlags = vk_stages(vis),
        };
    }
    l->count = (uint32_t)count;
    VkDescriptorSetLayoutCreateInfo ci = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = (uint32_t)count,
        .pBindings = bindings,
    };
    if (d->vk.CreateDescriptorSetLayout(d->device, &ci, NULL, &l->dsl) != VK_SUCCESS) {
        free(l);
        return sgl_vk_fail(d, "vkCreateDescriptorSetLayout failed");
    }
    return VK_HANDLE(l);
}

uint64_t sgl_layout(uint64_t device, const uint32_t *words, size_t count) {
    if ((!words && count) || count % 3 || count > VK_MAX_ENTRIES * 3) return 0;
    uint32_t ex[VK_MAX_ENTRIES * 4];
    size_t n = count / 3;
    for (size_t i = 0; i < n; ++i) {
        ex[i * 4] = words[i * 3];
        ex[i * 4 + 1] = words[i * 3 + 1];
        ex[i * 4 + 2] = words[i * 3 + 2];
        ex[i * 4 + 3] = 0;
    }
    return sgl_layout_ex(device, ex, n * 4);
}

static void destroy_group(void *p) {
    SglVkGroup *g = (SglVkGroup *)p;
    SglVkDevice *d = g->hdr.dev;
    if (g->pool) d->vk.DestroyDescriptorPool(d->device, g->pool, NULL);
    for (size_t i = 0; i < g->ref_count; ++i) sgl_vk_release_obj(g->refs[i]);
    free(g->refs);
    if (g->layout) sgl_vk_release_obj(g->layout);
}

uint64_t sgl_group_ex(uint64_t device, uint64_t layout, const uint64_t *words, size_t n) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    SglVkLayout *l = VK_OBJ(SglVkLayout, layout);
    if (!d || !l || !valid_group(words, n)) return 0;
    size_t count = n / 5;
    if (count != l->count) return 0;

    SglVkGroup *g = calloc(1, sizeof(*g));
    if (!g) return 0;
    sgl_vk_obj_init(&g->hdr, 7, d, destroy_group);
    sgl_vk_retain_obj(l);
    g->layout = l;

    VkDescriptorPoolSize sizes[VK_MAX_ENTRIES];
    uint32_t size_count = 0;
    for (uint32_t i = 0; i < l->count; ++i) {
        VkDescriptorType dt = l->entries[i].desc_type;
        bool found = false;
        for (uint32_t j = 0; j < size_count; ++j) {
            if (sizes[j].type == dt) { sizes[j].descriptorCount++; found = true; break; }
        }
        if (!found) sizes[size_count++] = (VkDescriptorPoolSize){dt, 1};
    }
    if (size_count == 0) sizes[size_count++] = (VkDescriptorPoolSize){VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 1};

    VkDescriptorPoolCreateInfo pci = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = 1,
        .poolSizeCount = size_count,
        .pPoolSizes = sizes,
    };
    if (d->vk.CreateDescriptorPool(d->device, &pci, NULL, &g->pool) != VK_SUCCESS) {
        sgl_vk_release_obj(g);
        return sgl_vk_fail(d, "vkCreateDescriptorPool failed");
    }
    VkDescriptorSetAllocateInfo dsai = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = g->pool,
        .descriptorSetCount = 1,
        .pSetLayouts = &l->dsl,
    };
    if (d->vk.AllocateDescriptorSets(d->device, &dsai, &g->set) != VK_SUCCESS) {
        sgl_vk_release_obj(g);
        return sgl_vk_fail(d, "vkAllocateDescriptorSets failed");
    }

    if (count) {
        g->refs = calloc(count, sizeof(*g->refs));
        if (!g->refs) { sgl_vk_release_obj(g); return 0; }
    }

    VkWriteDescriptorSet writes[VK_MAX_ENTRIES];
    VkDescriptorBufferInfo buf_infos[VK_MAX_ENTRIES];
    VkDescriptorImageInfo img_infos[VK_MAX_ENTRIES];
    VkWriteDescriptorSetAccelerationStructureKHR as_infos[VK_MAX_ENTRIES];
    VkAccelerationStructureKHR as_handles[VK_MAX_ENTRIES];

    for (size_t i = 0; i < count; ++i) {
        uint32_t binding = (uint32_t)words[i * 5];
        uint32_t kind = (uint32_t)words[i * 5 + 1];
        uint64_t handle = words[i * 5 + 2];
        uint64_t offset = words[i * 5 + 3];
        uint64_t size = words[i * 5 + 4];
        const SglVkEntry *e = NULL;
        for (uint32_t j = 0; j < l->count; ++j)
            if (l->entries[j].binding == binding) { e = &l->entries[j]; break; }
        if (!e) { sgl_vk_release_obj(g); return 0; }

        writes[i] = (VkWriteDescriptorSet){
            .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = g->set,
            .dstBinding = binding,
            .descriptorCount = 1,
            .descriptorType = e->desc_type,
        };
        if (kind == 1) {
            SglVkBuffer *b = VK_OBJ(SglVkBuffer, handle);
            if (!b || offset > b->size || size > b->size - offset) { sgl_vk_release_obj(g); return 0; }
            buf_infos[i] = (VkDescriptorBufferInfo){
                .buffer = b->buffer,
                .offset = offset,
                .range = size ? size : (b->size - offset),
            };
            writes[i].pBufferInfo = &buf_infos[i];
            sgl_vk_retain_obj(b);
            g->refs[g->ref_count++] = &b->hdr;
        } else if (kind == 2) {
            SglVkSampler *s = VK_OBJ(SglVkSampler, handle);
            if (!s) { sgl_vk_release_obj(g); return 0; }
            img_infos[i] = (VkDescriptorImageInfo){.sampler = s->sampler};
            writes[i].pImageInfo = &img_infos[i];
            sgl_vk_retain_obj(s);
            g->refs[g->ref_count++] = &s->hdr;
        } else if (kind == 3) {
            SglVkView *v = VK_OBJ(SglVkView, handle);
            if (!v) { sgl_vk_release_obj(g); return 0; }
            img_infos[i] = (VkDescriptorImageInfo){.imageView = v->view, .imageLayout = v->texture->layout};
            writes[i].pImageInfo = &img_infos[i];
            sgl_vk_retain_obj(v);
            g->refs[g->ref_count++] = &v->hdr;
        } else if (kind == 4) {
            SglVkTlas *t = VK_OBJ(SglVkTlas, handle);
            if (!t || !t->accel) { sgl_vk_release_obj(g); return 0; }
            as_handles[i] = t->accel;
            as_infos[i] = (VkWriteDescriptorSetAccelerationStructureKHR){
                .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET_ACCELERATION_STRUCTURE_KHR,
                .accelerationStructureCount = 1,
                .pAccelerationStructures = &as_handles[i],
            };
            writes[i].pNext = &as_infos[i];
            sgl_vk_retain_obj(t);
            g->refs[g->ref_count++] = &t->hdr;
            g->tlas = t;
        } else {
            sgl_vk_release_obj(g);
            return 0;
        }
    }
    if (count) d->vk.UpdateDescriptorSets(d->device, (uint32_t)count, writes, 0, NULL);
    return VK_HANDLE(g);
}

uint64_t sgl_group(uint64_t d, uint64_t layout, const uint64_t *words, size_t count) {
    if ((!words && count) || count % 3 || count > VK_MAX_ENTRIES * 3) return 0;
    uint64_t ex[VK_MAX_ENTRIES * 5];
    size_t n = count / 3;
    for (size_t i = 0; i < n; ++i) {
        ex[i * 5] = words[i * 3];
        ex[i * 5 + 1] = words[i * 3 + 1];
        ex[i * 5 + 2] = words[i * 3 + 2];
        ex[i * 5 + 3] = 0;
        ex[i * 5 + 4] = 0;
    }
    return sgl_group_ex(d, layout, ex, n * 5);
}

void sgl_retain(uint32_t kind, uint64_t handle) {
    (void)kind;
    sgl_vk_retain_obj((void *)(uintptr_t)handle);
}

void sgl_retain_view(uint64_t view) { sgl_retain(3, view); }

void sgl_release(uint32_t kind, uint64_t handle) {
    (void)kind;
    sgl_vk_release_obj((void *)(uintptr_t)handle);
}
