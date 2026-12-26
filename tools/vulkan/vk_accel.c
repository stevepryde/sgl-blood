// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct Vulkan 1.3 bindless ray maps (descriptor indexing) & HW RT (VK_KHR_acceleration_structure).
#include "vk_internal.h"

uint64_t sgl_vk_rt_limits(SglVkDevice *d, uint32_t which) {
    if (which == 17) return d->has_ray_maps ? d->ray_maps_slots : 0;
    if (!d->has_hw_rt) return 0;
    switch (which) {
        case 18: return 1;
        case 19: return d->max_blas_prims;
        case 20: return d->max_blas_geoms;
        case 21: return d->max_tlas_insts;
        case 22: return 16;
        case 23: return 1;
        default: return 0;
    }
}

static void destroy_ray_layout(void *p) {
    SglVkLayout *l = (SglVkLayout *)p;
    if (l->dsl) l->hdr.dev->vk.DestroyDescriptorSetLayout(l->hdr.dev->device, l->dsl, NULL);
}

uint64_t sgl_layout_ray_maps(uint64_t device, uint32_t slots) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d || !d->has_ray_maps || !slots || slots > d->ray_maps_slots) return 0;
    SglVkLayout *l = calloc(1, sizeof(*l));
    if (!l) return 0;
    sgl_vk_obj_init(&l->hdr, 6, d, destroy_ray_layout);
    l->is_ray_maps = true;
    l->count = 2;
    l->entries[0] = (SglVkEntry){.binding = 0, .array_count = slots * 2, .visibility = 7, .kind = 5,
                                 .desc_type = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE};
    l->entries[1] = (SglVkEntry){.binding = 1, .array_count = VK_MAP_SAMPLERS, .visibility = 7, .kind = 3,
                                 .desc_type = VK_DESCRIPTOR_TYPE_SAMPLER};

    VkDescriptorSetLayoutBinding bindings[2] = {
        {0, VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, slots * 2, VK_SHADER_STAGE_ALL, NULL},
        {1, VK_DESCRIPTOR_TYPE_SAMPLER, VK_MAP_SAMPLERS, VK_SHADER_STAGE_ALL, NULL},
    };
    VkDescriptorBindingFlags bflags[2] = {
        VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT,
        VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT,
    };
    VkDescriptorSetLayoutBindingFlagsCreateInfo bfci = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO,
        .bindingCount = 2,
        .pBindingFlags = bflags,
    };
    VkDescriptorSetLayoutCreateInfo ci = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .pNext = &bfci,
        .bindingCount = 2,
        .pBindings = bindings,
    };
    if (d->vk.CreateDescriptorSetLayout(d->device, &ci, NULL, &l->dsl) != VK_SUCCESS) {
        free(l);
        return sgl_vk_fail(d, "ray_maps descriptor set layout failed");
    }
    return VK_HANDLE(l);
}

static void destroy_ray_group(void *p) {
    SglVkGroup *g = (SglVkGroup *)p;
    SglVkDevice *d = g->hdr.dev;
    if (g->pool) d->vk.DestroyDescriptorPool(d->device, g->pool, NULL);
    for (size_t i = 0; i < g->ref_count; ++i) sgl_vk_release_obj(g->refs[i]);
    free(g->refs);
    free(g->textures);
    free(g->tex_layouts);
    if (g->layout) sgl_vk_release_obj(g->layout);
}

uint64_t sgl_group_ray_maps(uint64_t device, uint64_t layout, const uint64_t *views, size_t views_len,
                            const uint64_t *samplers, size_t samplers_len) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    SglVkLayout *l = VK_OBJ(SglVkLayout, layout);
    if (!d || !l || !l->is_ray_maps || !views || !samplers ||
        views_len != l->entries[0].array_count || samplers_len != VK_MAP_SAMPLERS)
        return 0;

    SglVkGroup *g = calloc(1, sizeof(*g));
    if (!g) return 0;
    sgl_vk_obj_init(&g->hdr, 7, d, destroy_ray_group);
    sgl_vk_retain_obj(l);
    g->layout = l;

    VkDescriptorPoolSize sizes[2] = {
        {VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, (uint32_t)views_len},
        {VK_DESCRIPTOR_TYPE_SAMPLER, (uint32_t)samplers_len},
    };
    VkDescriptorPoolCreateInfo pci = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = 1,
        .poolSizeCount = 2,
        .pPoolSizes = sizes,
    };
    if (d->vk.CreateDescriptorPool(d->device, &pci, NULL, &g->pool) != VK_SUCCESS) {
        sgl_vk_release_obj(g);
        return sgl_vk_fail(d, "ray_maps descriptor pool failed");
    }
    VkDescriptorSetAllocateInfo dsai = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = g->pool,
        .descriptorSetCount = 1,
        .pSetLayouts = &l->dsl,
    };
    if (d->vk.AllocateDescriptorSets(d->device, &dsai, &g->set) != VK_SUCCESS) {
        sgl_vk_release_obj(g);
        return sgl_vk_fail(d, "ray_maps descriptor set alloc failed");
    }

    VkDescriptorImageInfo *vinfos = calloc(views_len, sizeof(*vinfos));
    VkDescriptorImageInfo sinfos[VK_MAP_SAMPLERS];
    g->refs = calloc(views_len + samplers_len, sizeof(*g->refs));
    g->textures = calloc(views_len, sizeof(*g->textures));
    g->tex_layouts = calloc(views_len, sizeof(*g->tex_layouts));
    if (!vinfos || !g->refs || !g->textures || !g->tex_layouts) {
        free(vinfos);
        sgl_vk_release_obj(g);
        return 0;
    }

    for (size_t i = 0; i < views_len; ++i) {
        SglVkView *v = VK_OBJ(SglVkView, views[i]);
        if (!v) { free(vinfos); sgl_vk_release_obj(g); return 0; }
        vinfos[i] = (VkDescriptorImageInfo){.imageView = v->view, .imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL};
        sgl_vk_retain_obj(v);
        g->refs[g->ref_count++] = &v->hdr;
        g->textures[g->tex_count] = v->texture;
        g->tex_layouts[g->tex_count] = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        g->tex_count++;
    }
    for (size_t i = 0; i < samplers_len; ++i) {
        SglVkSampler *s = VK_OBJ(SglVkSampler, samplers[i]);
        if (!s) { free(vinfos); sgl_vk_release_obj(g); return 0; }
        sinfos[i] = (VkDescriptorImageInfo){.sampler = s->sampler};
        sgl_vk_retain_obj(s);
        g->refs[g->ref_count++] = &s->hdr;
    }

    VkWriteDescriptorSet writes[2] = {
        {.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = g->set, .dstBinding = 0,
         .descriptorCount = (uint32_t)views_len, .descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,
         .pImageInfo = vinfos},
        {.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = g->set, .dstBinding = 1,
         .descriptorCount = (uint32_t)samplers_len, .descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER,
         .pImageInfo = sinfos},
    };
    d->vk.UpdateDescriptorSets(d->device, 2, writes, 0, NULL);
    free(vinfos);
    return VK_HANDLE(g);
}

static bool alloc_accel_buffer(SglVkDevice *d, uint64_t size, VkBufferUsageFlags usage,
                               VkMemoryPropertyFlags mprops, VkBuffer *out_buf, VkDeviceMemory *out_mem,
                               VkDeviceAddress *out_addr) {
    VkBufferCreateInfo bci = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size ? size : 256,
        .usage = usage | VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    if (d->vk.CreateBuffer(d->device, &bci, NULL, out_buf) != VK_SUCCESS) return false;
    VkMemoryRequirements req;
    d->vk.GetBufferMemoryRequirements(d->device, *out_buf, &req);
    uint32_t mt = sgl_vk_find_memory_type(d, req.memoryTypeBits, mprops);
    if (mt == UINT32_MAX) mt = sgl_vk_find_memory_type(d, req.memoryTypeBits, 0);
    VkMemoryAllocateFlagsInfo afi = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO,
        .flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT,
    };
    VkMemoryAllocateInfo mai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .pNext = &afi,
        .allocationSize = req.size,
        .memoryTypeIndex = mt,
    };
    if (mt == UINT32_MAX || d->vk.AllocateMemory(d->device, &mai, NULL, out_mem) != VK_SUCCESS ||
        d->vk.BindBufferMemory(d->device, *out_buf, *out_mem, 0) != VK_SUCCESS) {
        d->vk.DestroyBuffer(d->device, *out_buf, NULL);
        *out_buf = VK_NULL_HANDLE;
        return false;
    }
    if (out_addr) {
        VkBufferDeviceAddressInfo ai = {
            .sType = VK_STRUCTURE_TYPE_BUFFER_DEVICE_ADDRESS_INFO,
            .buffer = *out_buf,
        };
        *out_addr = d->vk.GetBufferDeviceAddress(d->device, &ai);
    }
    return true;
}

bool sgl_vk_ensure_scratch(SglVkDevice *d, uint64_t size) {
    uint64_t need = size + d->accel_scratch_align;
    if (d->accel_scratch && d->accel_scratch_size >= need) return true;
    if (d->accel_scratch) {
        d->vk.DeviceWaitIdle(d->device);
        d->vk.DestroyBuffer(d->device, d->accel_scratch, NULL);
        d->vk.FreeMemory(d->device, d->accel_scratch_mem, NULL);
        d->accel_scratch = VK_NULL_HANDLE;
        d->accel_scratch_mem = VK_NULL_HANDLE;
        d->accel_scratch_size = 0;
    }
    if (!alloc_accel_buffer(d, need, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
                            &d->accel_scratch, &d->accel_scratch_mem, &d->accel_scratch_addr))
        return false;
    d->accel_scratch_size = need;
    return true;
}

static VkBuildAccelerationStructureFlagsKHR rt_flags(uint32_t f) {
    VkBuildAccelerationStructureFlagsKHR out = 0;
    if (f & 1u) out |= VK_BUILD_ACCELERATION_STRUCTURE_ALLOW_COMPACTION_BIT_KHR;
    if (f & 2u) out |= VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT_KHR;
    if (f & 4u) out |= VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT_KHR;
    if (f & 8u) out |= VK_BUILD_ACCELERATION_STRUCTURE_ALLOW_UPDATE_BIT_KHR;
    return out;
}

static void destroy_blas(void *p) {
    SglVkBlas *b = (SglVkBlas *)p;
    SglVkDevice *d = b->hdr.dev;
    if (b->compact_query) d->vk.DestroyQueryPool(d->device, b->compact_query, NULL);
    if (b->accel) d->vk.DestroyAccelerationStructureKHR(d->device, b->accel, NULL);
    if (b->buffer) d->vk.DestroyBuffer(d->device, b->buffer, NULL);
    if (b->memory) d->vk.FreeMemory(d->device, b->memory, NULL);
    free(b->max_prims);
    free(b->max_verts);
    free(b->indexed);
}

uint64_t sgl_blas_create(uint64_t device, const uint32_t *geometries, size_t geom_words, uint32_t flags) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d || !d->has_hw_rt || !geometries || !geom_words || (geom_words % 3) != 0) return 0;
    uint32_t gcount = (uint32_t)(geom_words / 3);
    if (gcount > d->max_blas_geoms) return 0;

    VkAccelerationStructureGeometryKHR *geoms = calloc(gcount, sizeof(*geoms));
    uint32_t *max_prims = calloc(gcount, sizeof(uint32_t));
    uint32_t *max_verts = calloc(gcount, sizeof(uint32_t));
    uint32_t *indexed = calloc(gcount, sizeof(uint32_t));
    if (!geoms || !max_prims || !max_verts || !indexed) {
        free(geoms); free(max_prims); free(max_verts); free(indexed);
        return 0;
    }

    for (uint32_t i = 0; i < gcount; ++i) {
        uint32_t vcount = geometries[i * 3];
        uint32_t icount = geometries[i * 3 + 1];
        uint32_t prims = icount ? icount / 3 : vcount / 3;
        if (!vcount || !prims) { free(geoms); free(max_prims); free(max_verts); free(indexed); return 0; }
        max_verts[i] = vcount;
        max_prims[i] = prims;
        indexed[i] = icount ? 1u : 0u;
        geoms[i] = (VkAccelerationStructureGeometryKHR){
            .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_KHR,
            .geometryType = VK_GEOMETRY_TYPE_TRIANGLES_KHR,
            .geometry.triangles = {
                .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_TRIANGLES_DATA_KHR,
                .vertexFormat = VK_FORMAT_R32G32B32_SFLOAT,
                .vertexStride = 12,
                .maxVertex = vcount - 1,
                .indexType = icount ? VK_INDEX_TYPE_UINT32 : VK_INDEX_TYPE_NONE_KHR,
            },
        };
    }

    VkAccelerationStructureBuildGeometryInfoKHR bgi = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
        .type = VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR,
        .flags = rt_flags(flags),
        .mode = VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR,
        .geometryCount = gcount,
        .pGeometries = geoms,
    };
    VkAccelerationStructureBuildSizesInfoKHR sizes = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_SIZES_INFO_KHR,
    };
    d->vk.GetAccelerationStructureBuildSizesKHR(
        d->device, VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR, &bgi, max_prims, &sizes);
    free(geoms);

    SglVkBlas *b = calloc(1, sizeof(*b));
    if (!b) { free(max_prims); free(max_verts); free(indexed); return 0; }
    sgl_vk_obj_init(&b->hdr, 12, d, destroy_blas);
    b->geom_count = gcount;
    b->max_prims = max_prims;
    b->max_verts = max_verts;
    b->indexed = indexed;
    b->flags = flags;
    b->build_scratch_size = sizes.buildScratchSize;

    if (!alloc_accel_buffer(d, sizes.accelerationStructureSize,
                            VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR,
                            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &b->buffer, &b->memory, NULL)) {
        sgl_vk_release_obj(b);
        return sgl_vk_fail(d, "BLAS buffer alloc failed");
    }
    VkAccelerationStructureCreateInfoKHR asci = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_CREATE_INFO_KHR,
        .buffer = b->buffer,
        .size = sizes.accelerationStructureSize,
        .type = VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR,
    };
    if (d->vk.CreateAccelerationStructureKHR(d->device, &asci, NULL, &b->accel) != VK_SUCCESS) {
        sgl_vk_release_obj(b);
        return sgl_vk_fail(d, "BLAS creation failed");
    }
    VkAccelerationStructureDeviceAddressInfoKHR dai = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_DEVICE_ADDRESS_INFO_KHR,
        .accelerationStructure = b->accel,
    };
    b->address = d->vk.GetAccelerationStructureDeviceAddressKHR(d->device, &dai);
    return VK_HANDLE(b);
}

void sgl_blas_prepare_compact(uint64_t blas_h) {
    SglVkBlas *b = VK_OBJ(SglVkBlas, blas_h);
    if (!b || !(b->flags & 1u)) return;
    if (atomic_load(&b->compact_state) == 2) return;
    SglVkDevice *d = b->hdr.dev;
    if (!b->compact_query) {
        VkQueryPoolCreateInfo qci = {
            .sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = VK_QUERY_TYPE_ACCELERATION_STRUCTURE_COMPACTED_SIZE_KHR,
            .queryCount = 1,
        };
        if (d->vk.CreateQueryPool(d->device, &qci, NULL, &b->compact_query) != VK_SUCCESS) return;
    }
    // Synchronously record and submit the compacted size query on the host queue.
    VkCommandBuffer cmd = VK_NULL_HANDLE;
    VkCommandBufferAllocateInfo ai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = d->queue->cmd_pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    if (d->vk.AllocateCommandBuffers(d->device, &ai, &cmd) != VK_SUCCESS) return;
    VkCommandBufferBeginInfo bi = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    d->vk.BeginCommandBuffer(cmd, &bi);
    d->vk.CmdResetQueryPool(cmd, b->compact_query, 0, 1);
    d->vk.CmdWriteAccelerationStructuresPropertiesKHR(
        cmd, 1, &b->accel, VK_QUERY_TYPE_ACCELERATION_STRUCTURE_COMPACTED_SIZE_KHR, b->compact_query, 0);
    d->vk.EndCommandBuffer(cmd);
    VkSubmitInfo si = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd};
    d->vk.QueueSubmit(d->queue->queue, 1, &si, VK_NULL_HANDLE);
    d->vk.QueueWaitIdle(d->queue->queue);
    d->vk.FreeCommandBuffers(d->device, d->queue->cmd_pool, 1, &cmd);
    uint64_t sz = 0;
    if (d->vk.GetQueryPoolResults(d->device, b->compact_query, 0, 1, sizeof(sz), &sz, sizeof(sz),
                                  VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT) == VK_SUCCESS && sz > 0) {
        b->compacted_size = sz;
        atomic_store(&b->compact_state, 2);
    }
}

uint32_t sgl_blas_compact_status(uint64_t blas_h) {
    SglVkBlas *b = VK_OBJ(SglVkBlas, blas_h);
    return b ? atomic_load(&b->compact_state) : 0;
}

uint64_t sgl_blas_compact(uint64_t queue_h, uint64_t blas_h) {
    SglVkQueue *q = VK_OBJ(SglVkQueue, queue_h);
    SglVkBlas *src = VK_OBJ(SglVkBlas, blas_h);
    if (!q || !src || atomic_load(&src->compact_state) != 2 || !src->compacted_size) return 0;
    SglVkDevice *d = q->dev;

    SglVkBlas *dst = calloc(1, sizeof(*dst));
    if (!dst) return 0;
    sgl_vk_obj_init(&dst->hdr, 12, d, destroy_blas);
    dst->flags = src->flags;
    dst->compacted_size = src->compacted_size;
    atomic_store(&dst->compact_state, 2);

    if (!alloc_accel_buffer(d, src->compacted_size, VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR,
                            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &dst->buffer, &dst->memory, NULL)) {
        sgl_vk_release_obj(dst);
        return 0;
    }
    VkAccelerationStructureCreateInfoKHR asci = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_CREATE_INFO_KHR,
        .buffer = dst->buffer,
        .size = src->compacted_size,
        .type = VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR,
    };
    if (d->vk.CreateAccelerationStructureKHR(d->device, &asci, NULL, &dst->accel) != VK_SUCCESS) {
        sgl_vk_release_obj(dst);
        return 0;
    }
    VkAccelerationStructureDeviceAddressInfoKHR dai = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_DEVICE_ADDRESS_INFO_KHR,
        .accelerationStructure = dst->accel,
    };
    dst->address = d->vk.GetAccelerationStructureDeviceAddressKHR(d->device, &dai);

    VkCommandBuffer cmd = VK_NULL_HANDLE;
    VkCommandBufferAllocateInfo ai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = q->cmd_pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    if (d->vk.AllocateCommandBuffers(d->device, &ai, &cmd) != VK_SUCCESS) {
        sgl_vk_release_obj(dst);
        return 0;
    }
    VkCommandBufferBeginInfo bi = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                                   .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    d->vk.BeginCommandBuffer(cmd, &bi);
    VkCopyAccelerationStructureInfoKHR copy = {
        .sType = VK_STRUCTURE_TYPE_COPY_ACCELERATION_STRUCTURE_INFO_KHR,
        .src = src->accel,
        .dst = dst->accel,
        .mode = VK_COPY_ACCELERATION_STRUCTURE_MODE_COMPACT_KHR,
    };
    d->vk.CmdCopyAccelerationStructureKHR(cmd, &copy);
    sgl_vk_memory_barrier(d, cmd);
    d->vk.EndCommandBuffer(cmd);
    VkSubmitInfo si = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd};
    d->vk.QueueSubmit(q->queue, 1, &si, VK_NULL_HANDLE);
    d->vk.QueueWaitIdle(q->queue);
    d->vk.FreeCommandBuffers(d->device, q->cmd_pool, 1, &cmd);
    return VK_HANDLE(dst);
}

static void destroy_tlas(void *p) {
    SglVkTlas *t = (SglVkTlas *)p;
    SglVkDevice *d = t->hdr.dev;
    if (t->instance_mapped) d->vk.UnmapMemory(d->device, t->instance_mem);
    if (t->instance_buf) d->vk.DestroyBuffer(d->device, t->instance_buf, NULL);
    if (t->instance_mem) d->vk.FreeMemory(d->device, t->instance_mem, NULL);
    if (t->accel) d->vk.DestroyAccelerationStructureKHR(d->device, t->accel, NULL);
    if (t->buffer) d->vk.DestroyBuffer(d->device, t->buffer, NULL);
    if (t->memory) d->vk.FreeMemory(d->device, t->memory, NULL);
}

uint64_t sgl_tlas_create(uint64_t device, uint32_t max_instances, uint32_t flags) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    if (!d || !d->has_hw_rt || !max_instances || max_instances > d->max_tlas_insts) return 0;

    VkAccelerationStructureGeometryKHR geom = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_KHR,
        .geometryType = VK_GEOMETRY_TYPE_INSTANCES_KHR,
        .geometry.instances = {
            .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_INSTANCES_DATA_KHR,
        },
    };
    VkAccelerationStructureBuildGeometryInfoKHR bgi = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
        .type = VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR,
        .flags = rt_flags(flags),
        .mode = VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR,
        .geometryCount = 1,
        .pGeometries = &geom,
    };
    VkAccelerationStructureBuildSizesInfoKHR sizes = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_SIZES_INFO_KHR,
    };
    d->vk.GetAccelerationStructureBuildSizesKHR(
        d->device, VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR, &bgi, &max_instances, &sizes);

    SglVkTlas *t = calloc(1, sizeof(*t));
    if (!t) return 0;
    sgl_vk_obj_init(&t->hdr, 13, d, destroy_tlas);
    t->max_instances = max_instances;
    t->flags = flags;
    t->build_scratch_size = sizes.buildScratchSize;

    if (!alloc_accel_buffer(d, sizes.accelerationStructureSize,
                            VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR,
                            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &t->buffer, &t->memory, NULL)) {
        sgl_vk_release_obj(t);
        return sgl_vk_fail(d, "TLAS buffer alloc failed");
    }
    VkAccelerationStructureCreateInfoKHR asci = {
        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_CREATE_INFO_KHR,
        .buffer = t->buffer,
        .size = sizes.accelerationStructureSize,
        .type = VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR,
    };
    if (d->vk.CreateAccelerationStructureKHR(d->device, &asci, NULL, &t->accel) != VK_SUCCESS) {
        sgl_vk_release_obj(t);
        return sgl_vk_fail(d, "TLAS creation failed");
    }
    uint64_t ibytes = (uint64_t)max_instances * sizeof(VkAccelerationStructureInstanceKHR);
    if (!alloc_accel_buffer(d, ibytes, VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR,
                            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
                            &t->instance_buf, &t->instance_mem, NULL) ||
        d->vk.MapMemory(d->device, t->instance_mem, 0, ibytes, 0, &t->instance_mapped) != VK_SUCCESS) {
        sgl_vk_release_obj(t);
        return sgl_vk_fail(d, "TLAS instance buffer alloc failed");
    }
    return VK_HANDLE(t);
}

void sgl_build_accel(uint64_t enc_h, const uint64_t *blas_handles, size_t blas_count,
                     const uint32_t *blas_geom_counts, size_t blas_geom_counts_len,
                     const uint64_t *blas_geom_words, size_t blas_geom_words_len,
                     uint64_t tlas_h, const uint64_t *tlas_blas, size_t tlas_count,
                     const uint32_t *tlas_meta, size_t tlas_meta_len,
                     const float *tlas_transforms, size_t tlas_transforms_len) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, enc_h);
    if (!enc || !enc->dev->has_hw_rt) return;
    SglVkDevice *d = enc->dev;

    if (blas_count && blas_handles && blas_geom_counts && blas_geom_counts_len == blas_count) {
        size_t woff = 0;
        for (size_t i = 0; i < blas_count; ++i) {
            SglVkBlas *b = VK_OBJ(SglVkBlas, blas_handles[i]);
            uint32_t gc = blas_geom_counts[i];
            if (!b || !gc || woff + (size_t)gc * 8 > blas_geom_words_len) return;
            if (!sgl_vk_ensure_scratch(d, b->build_scratch_size)) return;

            VkAccelerationStructureGeometryKHR *geoms = calloc(gc, sizeof(*geoms));
            VkAccelerationStructureBuildRangeInfoKHR *ranges = calloc(gc, sizeof(*ranges));
            if (!geoms || !ranges) { free(geoms); free(ranges); return; }

            for (uint32_t g = 0; g < gc; ++g) {
                const uint64_t *w = blas_geom_words + woff + (size_t)g * 8;
                SglVkBuffer *vb = VK_OBJ(SglVkBuffer, w[0]);
                uint64_t stride = w[1], first_v = w[2], vcount = w[3];
                SglVkBuffer *ib = VK_OBJ(SglVkBuffer, w[4]);
                uint64_t first_i = w[5], icount = w[6], gflags = w[7];
                if (!vb) { free(geoms); free(ranges); return; }
                sgl_vk_encoder_ref(enc, vb);
                if (ib) sgl_vk_encoder_ref(enc, ib);
                geoms[g] = (VkAccelerationStructureGeometryKHR){
                    .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_KHR,
                    .flags = (gflags & 1u) ? VK_GEOMETRY_OPAQUE_BIT_KHR : 0,
                    .geometryType = VK_GEOMETRY_TYPE_TRIANGLES_KHR,
                    .geometry.triangles = {
                        .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_TRIANGLES_DATA_KHR,
                        .vertexFormat = VK_FORMAT_R32G32B32_SFLOAT,
                        .vertexData.deviceAddress = vb->device_addr + first_v * stride,
                        .vertexStride = stride,
                        .maxVertex = (uint32_t)(vcount ? vcount - 1 : 0),
                        .indexType = ib ? VK_INDEX_TYPE_UINT32 : VK_INDEX_TYPE_NONE_KHR,
                        .indexData.deviceAddress = ib ? (ib->device_addr + first_i * 4) : 0,
                    },
                };
                ranges[g] = (VkAccelerationStructureBuildRangeInfoKHR){
                    .primitiveCount = (uint32_t)(ib ? icount / 3 : vcount / 3),
                };
            }
            woff += (size_t)gc * 8;
            uint64_t align = d->accel_scratch_align;
            VkDeviceAddress scratch = (d->accel_scratch_addr + align - 1) & ~(align - 1);
            VkAccelerationStructureBuildGeometryInfoKHR bgi = {
                .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
                .type = VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR,
                .flags = rt_flags(b->flags),
                .mode = VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR,
                .dstAccelerationStructure = b->accel,
                .geometryCount = gc,
                .pGeometries = geoms,
                .scratchData.deviceAddress = scratch,
            };
            const VkAccelerationStructureBuildRangeInfoKHR *prange = ranges;
            d->vk.CmdBuildAccelerationStructuresKHR(enc->cmd, 1, &bgi, &prange);
            sgl_vk_memory_barrier(d, enc->cmd);
            sgl_vk_encoder_ref(enc, b);
            free(geoms);
            free(ranges);
        }
    }

    if (tlas_h) {
        SglVkTlas *t = VK_OBJ(SglVkTlas, tlas_h);
        if (!t || tlas_count > t->max_instances ||
            (tlas_count && (!tlas_blas || !tlas_meta || tlas_meta_len < tlas_count * 2 ||
                            !tlas_transforms || tlas_transforms_len < tlas_count * 12)))
            return;
        if (!sgl_vk_ensure_scratch(d, t->build_scratch_size)) return;

        VkAccelerationStructureInstanceKHR *insts = (VkAccelerationStructureInstanceKHR *)t->instance_mapped;
        for (size_t i = 0; i < tlas_count; ++i) {
            SglVkBlas *b = VK_OBJ(SglVkBlas, tlas_blas[i]);
            if (!b) return;
            sgl_vk_encoder_ref(enc, b);
            const float *m = tlas_transforms + i * 12;
            uint32_t custom_id = tlas_meta[i * 2] & 0x00ffffffu;
            uint32_t mask = tlas_meta[i * 2 + 1] & 0xffu;
            memset(&insts[i], 0, sizeof(insts[i]));
            for (int r = 0; r < 3; ++r)
                for (int c = 0; c < 4; ++c)
                    insts[i].transform.matrix[r][c] = m[r * 4 + c];
            insts[i].instanceCustomIndex = custom_id;
            insts[i].mask = mask;
            insts[i].accelerationStructureReference = b->address;
        }

        VkBufferDeviceAddressInfo iai = {
            .sType = VK_STRUCTURE_TYPE_BUFFER_DEVICE_ADDRESS_INFO,
            .buffer = t->instance_buf,
        };
        VkAccelerationStructureGeometryKHR geom = {
            .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_KHR,
            .geometryType = VK_GEOMETRY_TYPE_INSTANCES_KHR,
            .geometry.instances = {
                .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_INSTANCES_DATA_KHR,
                .data.deviceAddress = d->vk.GetBufferDeviceAddress(d->device, &iai),
            },
        };
        uint64_t align = d->accel_scratch_align;
        VkDeviceAddress scratch = (d->accel_scratch_addr + align - 1) & ~(align - 1);
        VkAccelerationStructureBuildGeometryInfoKHR bgi = {
            .sType = VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
            .type = VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR,
            .flags = rt_flags(t->flags),
            .mode = VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR,
            .dstAccelerationStructure = t->accel,
            .geometryCount = 1,
            .pGeometries = &geom,
            .scratchData.deviceAddress = scratch,
        };
        VkAccelerationStructureBuildRangeInfoKHR range = {.primitiveCount = (uint32_t)tlas_count};
        const VkAccelerationStructureBuildRangeInfoKHR *prange = &range;
        d->vk.CmdBuildAccelerationStructuresKHR(enc->cmd, 1, &bgi, &prange);
        sgl_vk_memory_barrier(d, enc->cmd);
        sgl_vk_encoder_ref(enc, t);
    }
}

uint64_t sgl_metalfx_create(uint64_t d, uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                            uint32_t cf, uint32_t df, uint32_t mf, uint32_t of) {
    (void)d; (void)iw; (void)ih; (void)ow; (void)oh; (void)cf; (void)df; (void)mf; (void)of;
    return 0;
}

uint32_t sgl_metalfx_encode(uint64_t enc, uint64_t sc, uint64_t c, uint64_t d, uint64_t m, uint64_t o,
                            float jx, float jy, float msx, float msy, uint32_t reset) {
    (void)enc; (void)sc; (void)c; (void)d; (void)m; (void)o;
    (void)jx; (void)jy; (void)msx; (void)msy; (void)reset;
    return 0;
}
