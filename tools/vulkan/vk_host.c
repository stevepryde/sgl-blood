// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct Vulkan 1.3 host lifecycle, queue, staging uploads, timestamps, and WSI swapchain.
#ifndef _WIN32
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <dlfcn.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#else
#include <direct.h>
#endif

#include "vk_internal.h"

static bool has_ext(const VkExtensionProperties *exts, uint32_t count, const char *name) {
    for (uint32_t i = 0; i < count; ++i)
        if (!strcmp(exts[i].extensionName, name)) return true;
    return false;
}

static VKAPI_ATTR VkBool32 VKAPI_CALL validation_message(
    VkDebugUtilsMessageSeverityFlagBitsEXT severity, VkDebugUtilsMessageTypeFlagsEXT type,
    const VkDebugUtilsMessengerCallbackDataEXT *data, void *user) {
    (void)type;
    if (severity & VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT)
        sgl_vk_fail(user, data->pMessage);
    else
        fprintf(stderr, "sgl.vulkan warning: %s\n", data->pMessage);
    return VK_FALSE;
}

static bool load_vulkan_loader(SglVkDevice *dev) {
#ifdef _WIN32
    HMODULE lib = LoadLibraryA("vulkan-1.dll");
    if (!lib) return false;
    dev->loader_lib = (void *)lib;
    dev->vk.GetInstanceProcAddr =
        (PFN_vkGetInstanceProcAddr)(void *)GetProcAddress(lib, "vkGetInstanceProcAddr");
#else
    void *lib = dlopen("libvulkan.so.1", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) lib = dlopen("libvulkan.so", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) return false;
    dev->loader_lib = lib;
    *(void **)(&dev->vk.GetInstanceProcAddr) = dlsym(lib, "vkGetInstanceProcAddr");
#endif
    if (!dev->vk.GetInstanceProcAddr) return false;
#define GLOAD(name) dev->vk.name = (PFN_vk##name)dev->vk.GetInstanceProcAddr(NULL, "vk" #name)
    GLOAD(EnumerateInstanceVersion);
    GLOAD(EnumerateInstanceExtensionProperties);
    GLOAD(CreateInstance);
#undef GLOAD
    return dev->vk.CreateInstance != NULL;
}

static void load_instance_procs(SglVkDevice *dev) {
#define ILOAD(name) dev->vk.name = (PFN_vk##name)dev->vk.GetInstanceProcAddr(dev->instance, "vk" #name)
    ILOAD(GetDeviceProcAddr);
    ILOAD(DestroyInstance);
    ILOAD(CreateDebugUtilsMessengerEXT);
    ILOAD(DestroyDebugUtilsMessengerEXT);
    ILOAD(EnumeratePhysicalDevices);
    ILOAD(GetPhysicalDeviceProperties);
    ILOAD(GetPhysicalDeviceProperties2);
    ILOAD(GetPhysicalDeviceFeatures2);
    ILOAD(GetPhysicalDeviceMemoryProperties);
    ILOAD(GetPhysicalDeviceQueueFamilyProperties);
    ILOAD(GetPhysicalDeviceFormatProperties);
    ILOAD(EnumerateDeviceExtensionProperties);
    ILOAD(CreateDevice);
    ILOAD(DestroySurfaceKHR);
    ILOAD(GetPhysicalDeviceSurfaceSupportKHR);
    ILOAD(GetPhysicalDeviceSurfaceCapabilitiesKHR);
    ILOAD(GetPhysicalDeviceSurfaceFormatsKHR);
    ILOAD(GetPhysicalDeviceSurfacePresentModesKHR);
#undef ILOAD
    dev->vk.CreateXlibSurfaceKHR =
        (PFN_sglVkCreateXlibSurfaceKHR)dev->vk.GetInstanceProcAddr(dev->instance, "vkCreateXlibSurfaceKHR");
    dev->vk.CreateWaylandSurfaceKHR =
        (PFN_sglVkCreateWaylandSurfaceKHR)dev->vk.GetInstanceProcAddr(dev->instance, "vkCreateWaylandSurfaceKHR");
    dev->vk.CreateWin32SurfaceKHR =
        (PFN_sglVkCreateWin32SurfaceKHR)dev->vk.GetInstanceProcAddr(dev->instance, "vkCreateWin32SurfaceKHR");
}

static bool load_device_procs(SglVkDevice *dev) {
#define DLOAD(name) do { \
    dev->vk.name = (PFN_vk##name)dev->vk.GetDeviceProcAddr(dev->device, "vk" #name); \
    if (!dev->vk.name) return false; \
} while (0)
    DLOAD(DestroyDevice);
    DLOAD(GetDeviceQueue);
    DLOAD(DeviceWaitIdle);
    DLOAD(QueueWaitIdle);
    DLOAD(QueueSubmit);
    DLOAD(AllocateMemory);
    DLOAD(FreeMemory);
    DLOAD(MapMemory);
    DLOAD(UnmapMemory);
    DLOAD(CreateBuffer);
    DLOAD(DestroyBuffer);
    DLOAD(GetBufferMemoryRequirements);
    DLOAD(BindBufferMemory);
    DLOAD(GetBufferDeviceAddress);
    DLOAD(CreateImage);
    DLOAD(DestroyImage);
    DLOAD(GetImageMemoryRequirements);
    DLOAD(BindImageMemory);
    DLOAD(CreateImageView);
    DLOAD(DestroyImageView);
    DLOAD(CreateSampler);
    DLOAD(DestroySampler);
    DLOAD(CreateShaderModule);
    DLOAD(DestroyShaderModule);
    DLOAD(CreateDescriptorSetLayout);
    DLOAD(DestroyDescriptorSetLayout);
    DLOAD(CreateDescriptorPool);
    DLOAD(DestroyDescriptorPool);
    DLOAD(AllocateDescriptorSets);
    DLOAD(UpdateDescriptorSets);
    DLOAD(CreatePipelineLayout);
    DLOAD(DestroyPipelineLayout);
    DLOAD(CreatePipelineCache);
    DLOAD(DestroyPipelineCache);
    DLOAD(GetPipelineCacheData);
    DLOAD(CreateGraphicsPipelines);
    DLOAD(CreateComputePipelines);
    DLOAD(DestroyPipeline);
    DLOAD(CreateCommandPool);
    DLOAD(DestroyCommandPool);
    DLOAD(ResetCommandPool);
    DLOAD(AllocateCommandBuffers);
    DLOAD(FreeCommandBuffers);
    DLOAD(BeginCommandBuffer);
    DLOAD(EndCommandBuffer);
    DLOAD(ResetCommandBuffer);
    DLOAD(CreateFence);
    DLOAD(DestroyFence);
    DLOAD(WaitForFences);
    DLOAD(GetFenceStatus);
    DLOAD(ResetFences);
    DLOAD(CreateSemaphore);
    DLOAD(DestroySemaphore);
    DLOAD(CreateQueryPool);
    DLOAD(DestroyQueryPool);
    DLOAD(GetQueryPoolResults);
    DLOAD(CmdResetQueryPool);
    DLOAD(CmdWriteTimestamp2);
    DLOAD(CmdPipelineBarrier2);
    DLOAD(CmdCopyBuffer);
    DLOAD(CmdFillBuffer);
    DLOAD(CmdCopyBufferToImage);
    DLOAD(CmdCopyImageToBuffer);
    DLOAD(CmdCopyImage);
    DLOAD(CmdBeginRendering);
    DLOAD(CmdEndRendering);
    DLOAD(CmdBindPipeline);
    DLOAD(CmdBindDescriptorSets);
    DLOAD(CmdBindVertexBuffers);
    DLOAD(CmdBindIndexBuffer);
    DLOAD(CmdSetViewport);
    DLOAD(CmdSetScissor);
    DLOAD(CmdSetStencilReference);
    DLOAD(CmdSetBlendConstants);
    DLOAD(CmdDraw);
    DLOAD(CmdDrawIndexed);
    DLOAD(CmdDrawIndirect);
    DLOAD(CmdDrawIndexedIndirect);
    DLOAD(CmdDispatch);
    DLOAD(CmdDispatchIndirect);
#undef DLOAD
#define DOPT(name) dev->vk.name = (PFN_vk##name)dev->vk.GetDeviceProcAddr(dev->device, "vk" #name)
    DOPT(CreateSwapchainKHR);
    DOPT(DestroySwapchainKHR);
    DOPT(GetSwapchainImagesKHR);
    DOPT(AcquireNextImageKHR);
    DOPT(QueuePresentKHR);
    DOPT(CreateAccelerationStructureKHR);
    DOPT(DestroyAccelerationStructureKHR);
    DOPT(GetAccelerationStructureBuildSizesKHR);
    DOPT(GetAccelerationStructureDeviceAddressKHR);
    DOPT(CmdBuildAccelerationStructuresKHR);
    DOPT(CmdWriteAccelerationStructuresPropertiesKHR);
    DOPT(CmdCopyAccelerationStructureKHR);
#undef DOPT
    return true;
}

uint32_t sgl_vk_find_memory_type(SglVkDevice *dev, uint32_t type_bits, VkMemoryPropertyFlags req) {
    for (uint32_t i = 0; i < dev->mem_props.memoryTypeCount; ++i) {
        if ((type_bits & (1u << i)) && (dev->mem_props.memoryTypes[i].propertyFlags & req) == req)
            return i;
    }
    return UINT32_MAX;
}

static void open_pipeline_cache(SglVkDevice *dev) {
    const char *env = getenv("SGL_PIPELINE_CACHE");
    if (env && (!*env || !strcmp(env, "0") || !strcmp(env, "off"))) return;
    if (env) {
        snprintf(dev->cache_path, sizeof(dev->cache_path), "%s", env);
    } else {
        const char *home = getenv("HOME");
#ifdef _WIN32
        if (!home) home = getenv("LOCALAPPDATA");
        if (!home) home = getenv("USERPROFILE");
#endif
        if (home && *home) {
            snprintf(dev->cache_path, sizeof(dev->cache_path), "%s/.cache/sgl-blood/vk_pipeline_cache.bin", home);
        }
    }
    uint8_t *initial = NULL;
    size_t initial_len = 0;
    if (dev->cache_path[0]) {
        FILE *f = fopen(dev->cache_path, "rb");
        if (f) {
            if (fseek(f, 0, SEEK_END) == 0) {
                long sz = ftell(f);
                if (sz > 0 && sz < 128 * 1024 * 1024 && fseek(f, 0, SEEK_SET) == 0) {
                    initial = malloc((size_t)sz);
                    if (initial && fread(initial, 1, (size_t)sz, f) == (size_t)sz) initial_len = (size_t)sz;
                    else { free(initial); initial = NULL; }
                }
            }
            fclose(f);
        }
    }
    VkPipelineCacheCreateInfo ci = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO,
        .initialDataSize = initial_len,
        .pInitialData = initial,
    };
    if (dev->vk.CreatePipelineCache(dev->device, &ci, NULL, &dev->cache) != VK_SUCCESS && initial) {
        ci.initialDataSize = 0;
        ci.pInitialData = NULL;
        (void)dev->vk.CreatePipelineCache(dev->device, &ci, NULL, &dev->cache);
    }
    free(initial);
}

static void save_pipeline_cache(SglVkDevice *dev) {
    if (!dev->cache || !dev->cache_path[0]) return;
    size_t sz = 0;
    if (dev->vk.GetPipelineCacheData(dev->device, dev->cache, &sz, NULL) != VK_SUCCESS || !sz) return;
    uint8_t *buf = malloc(sz);
    if (!buf) return;
    if (dev->vk.GetPipelineCacheData(dev->device, dev->cache, &sz, buf) == VK_SUCCESS) {
        // Ensure parent dirs exist (best effort).
        char dir[512];
        snprintf(dir, sizeof(dir), "%s", dev->cache_path);
        for (char *p = dir + 1; *p; ++p) {
            if (*p == '/' || *p == '\\') {
                char saved = *p;
                *p = '\0';
#ifdef _WIN32
                _mkdir(dir);
#else
                mkdir(dir, 0755);
#endif
                *p = saved;
            }
        }
        char tmp[540];
        snprintf(tmp, sizeof(tmp), "%s.tmp", dev->cache_path);
        FILE *f = fopen(tmp, "wb");
        if (f) {
            bool ok = fwrite(buf, 1, sz, f) == sz;
            fclose(f);
            if (ok) {
#ifdef _WIN32
                remove(dev->cache_path);
#endif
                rename(tmp, dev->cache_path);
            } else {
                remove(tmp);
            }
        }
    }
    free(buf);
}

static SglVkHost *create_host(int surface_kind, void *p0, uint64_t p1) {
    SglVkHost *host = calloc(1, sizeof(*host));
    SglVkDevice *dev = calloc(1, sizeof(*dev));
    SglVkQueue *q = calloc(1, sizeof(*q));
    if (!host || !dev || !q) { free(host); free(dev); free(q); return NULL; }
    sgl_mutex_init(&dev->lock);
    host->dev = dev;
    host->queue = q;
    dev->queue = q;
    q->dev = dev;

    if (!load_vulkan_loader(dev)) goto fail;

    uint32_t inst_ext_count = 0;
    dev->vk.EnumerateInstanceExtensionProperties(NULL, &inst_ext_count, NULL);
    VkExtensionProperties *inst_exts = inst_ext_count ? calloc(inst_ext_count, sizeof(*inst_exts)) : NULL;
    if (inst_exts) dev->vk.EnumerateInstanceExtensionProperties(NULL, &inst_ext_count, inst_exts);

    const char *req_inst_exts[8];
    uint32_t req_inst_count = 0;
    if (surface_kind != 0) {
        if (!has_ext(inst_exts, inst_ext_count, "VK_KHR_surface")) { free(inst_exts); goto fail; }
        req_inst_exts[req_inst_count++] = "VK_KHR_surface";
        const char *wsi = surface_kind == 1 ? "VK_KHR_xlib_surface"
                        : surface_kind == 2 ? "VK_KHR_wayland_surface"
                                            : "VK_KHR_win32_surface";
        if (!has_ext(inst_exts, inst_ext_count, wsi)) { free(inst_exts); goto fail; }
        req_inst_exts[req_inst_count++] = wsi;
    }
    free(inst_exts);

    const char *val = getenv("SGL_VK_VALIDATION");
    bool validate = val && !strcmp(val, "1");
    const char *layer = "VK_LAYER_KHRONOS_validation";
    if (validate) req_inst_exts[req_inst_count++] = VK_EXT_DEBUG_UTILS_EXTENSION_NAME;
    VkDebugUtilsMessengerCreateInfoEXT debug = {
        .sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
        .messageSeverity = VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT |
                           VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT,
        .messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT |
                       VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT |
                       VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT,
        .pfnUserCallback = validation_message,
        .pUserData = dev,
    };

    VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "sgl-blood",
        .apiVersion = VK_API_VERSION_1_3,
    };
    VkInstanceCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pNext = validate ? &debug : NULL,
        .pApplicationInfo = &app,
        .enabledLayerCount = validate ? 1 : 0,
        .ppEnabledLayerNames = validate ? &layer : NULL,
        .enabledExtensionCount = req_inst_count,
        .ppEnabledExtensionNames = req_inst_exts,
    };
    VkResult result = dev->vk.CreateInstance(&ici, NULL, &dev->instance);
    if (result != VK_SUCCESS) {
        if (validate) fprintf(stderr, "sgl.vulkan: vkCreateInstance with %s failed (%d)\n", layer, result);
        goto fail;
    }
    load_instance_procs(dev);
    if (validate && (!dev->vk.CreateDebugUtilsMessengerEXT || !dev->vk.DestroyDebugUtilsMessengerEXT ||
        dev->vk.CreateDebugUtilsMessengerEXT(dev->instance, &debug, NULL, &dev->debug_messenger) != VK_SUCCESS)) {
        sgl_vk_fail(dev, "could not install Vulkan validation callback");
        goto fail;
    }

    if (surface_kind == 1 && dev->vk.CreateXlibSurfaceKHR) {
        SglVkXlibSurfaceCreateInfoKHR sci = {
            .sType = VK_STRUCTURE_TYPE_XLIB_SURFACE_CREATE_INFO_KHR,
            .dpy = p0, .window = (unsigned long)p1,
        };
        if (dev->vk.CreateXlibSurfaceKHR(dev->instance, &sci, NULL, &host->surface) != VK_SUCCESS) goto fail;
    } else if (surface_kind == 2 && dev->vk.CreateWaylandSurfaceKHR) {
        SglVkWaylandSurfaceCreateInfoKHR sci = {
            .sType = VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR,
            .display = p0, .surface = (void *)(uintptr_t)p1,
        };
        if (dev->vk.CreateWaylandSurfaceKHR(dev->instance, &sci, NULL, &host->surface) != VK_SUCCESS) goto fail;
    } else if (surface_kind == 3 && dev->vk.CreateWin32SurfaceKHR) {
        SglVkWin32SurfaceCreateInfoKHR sci = {
            .sType = VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR,
            .hinstance = p0, .hwnd = (void *)(uintptr_t)p1,
        };
        if (dev->vk.CreateWin32SurfaceKHR(dev->instance, &sci, NULL, &host->surface) != VK_SUCCESS) goto fail;
    }

    uint32_t pd_count = 0;
    dev->vk.EnumeratePhysicalDevices(dev->instance, &pd_count, NULL);
    if (!pd_count) goto fail;
    VkPhysicalDevice *pds = calloc(pd_count, sizeof(*pds));
    if (!pds) goto fail;
    dev->vk.EnumeratePhysicalDevices(dev->instance, &pd_count, pds);

    int best_score = -1;
    VkPhysicalDevice best_pd = VK_NULL_HANDLE;
    uint32_t best_qf = UINT32_MAX;
    for (uint32_t i = 0; i < pd_count; ++i) {
        VkPhysicalDeviceProperties p;
        dev->vk.GetPhysicalDeviceProperties(pds[i], &p);
        if (p.apiVersion < VK_API_VERSION_1_3) continue;
        uint32_t qfc = 0;
        dev->vk.GetPhysicalDeviceQueueFamilyProperties(pds[i], &qfc, NULL);
        VkQueueFamilyProperties *qfs = qfc ? calloc(qfc, sizeof(*qfs)) : NULL;
        if (!qfs) continue;
        dev->vk.GetPhysicalDeviceQueueFamilyProperties(pds[i], &qfc, qfs);
        uint32_t chosen_qf = UINT32_MAX;
        for (uint32_t j = 0; j < qfc; ++j) {
            if ((qfs[j].queueFlags & (VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT)) !=
                (VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT)) continue;
            if (host->surface) {
                VkBool32 sup = VK_FALSE;
                dev->vk.GetPhysicalDeviceSurfaceSupportKHR(pds[i], j, host->surface, &sup);
                if (!sup) continue;
            }
            chosen_qf = j;
            break;
        }
        free(qfs);
        if (chosen_qf == UINT32_MAX) continue;
        int score = p.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 100
                  : p.deviceType == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 50
                  : p.deviceType == VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU ? 25 : 10;
        if (score > best_score) {
            best_score = score;
            best_pd = pds[i];
            best_qf = chosen_qf;
        }
    }
    free(pds);
    if (best_pd == VK_NULL_HANDLE) goto fail;

    dev->phys = best_pd;
    dev->queue_family = best_qf;
    dev->vk.GetPhysicalDeviceProperties(best_pd, &dev->props);
    dev->vk.GetPhysicalDeviceMemoryProperties(best_pd, &dev->mem_props);

    uint32_t qfc = 0;
    dev->vk.GetPhysicalDeviceQueueFamilyProperties(best_pd, &qfc, NULL);
    VkQueueFamilyProperties *qfs = calloc(qfc, sizeof(*qfs));
    if (qfs) {
        dev->vk.GetPhysicalDeviceQueueFamilyProperties(best_pd, &qfc, qfs);
        dev->has_timestamps = qfs[best_qf].timestampValidBits > 0 && dev->props.limits.timestampPeriod > 0.0f;
        dev->timestamp_period = dev->props.limits.timestampPeriod;
        free(qfs);
    }

    // Probe device extensions & features
    uint32_t dex_count = 0;
    dev->vk.EnumerateDeviceExtensionProperties(best_pd, NULL, &dex_count, NULL);
    VkExtensionProperties *dex = dex_count ? calloc(dex_count, sizeof(*dex)) : NULL;
    if (dex) dev->vk.EnumerateDeviceExtensionProperties(best_pd, NULL, &dex_count, dex);

    bool rt_exts = has_ext(dex, dex_count, "VK_KHR_acceleration_structure") &&
                   has_ext(dex, dex_count, "VK_KHR_ray_query") &&
                   has_ext(dex, dex_count, "VK_KHR_deferred_host_operations");
    const char *rt_off = getenv("SGL_DISABLE_HW_RT");
    if (rt_off && !strcmp(rt_off, "1")) rt_exts = false;

    VkPhysicalDeviceRayQueryFeaturesKHR rq_feat = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_RAY_QUERY_FEATURES_KHR};
    VkPhysicalDeviceAccelerationStructureFeaturesKHR as_feat = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR,
        .pNext = &rq_feat};
    VkPhysicalDeviceVulkan13Features f13 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
        .pNext = rt_exts ? (void *)&as_feat : NULL};
    VkPhysicalDeviceVulkan12Features f12 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &f13};
    VkPhysicalDeviceVulkan11Features f11 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, .pNext = &f12};
    VkPhysicalDeviceFeatures2 f2 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &f11};
    dev->vk.GetPhysicalDeviceFeatures2(best_pd, &f2);

    if (!f13.dynamicRendering || !f13.synchronization2) { free(dex); goto fail; }

    VkPhysicalDeviceAccelerationStructurePropertiesKHR as_props = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_PROPERTIES_KHR};
    VkPhysicalDeviceSubgroupProperties sg_props = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES,
        .pNext = rt_exts ? (void *)&as_props : NULL};
    VkPhysicalDeviceVulkan13Properties p13 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES, .pNext = &sg_props};
    VkPhysicalDeviceVulkan12Properties p12 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES, .pNext = &p13};
    VkPhysicalDeviceProperties2 p2 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &p12};
    dev->vk.GetPhysicalDeviceProperties2(best_pd, &p2);

    // Lavapipe 26.3.2 loses independent colour write masks after binding
    // a pipeline with zero colour slots. One unused slot avoids that reset.
    dev->pad_depth_only = p12.driverID == VK_DRIVER_ID_MESA_LLVMPIPE;
    dev->has_hw_rt = rt_exts && as_feat.accelerationStructure && rq_feat.rayQuery && f12.bufferDeviceAddress;
    dev->max_buffer_size = p13.maxBufferSize ? p13.maxBufferSize : (uint64_t)256 * 1024 * 1024;
    if (dev->has_hw_rt) {
        dev->max_blas_prims = as_props.maxPrimitiveCount > UINT32_MAX ? UINT32_MAX : (uint32_t)as_props.maxPrimitiveCount;
        dev->max_blas_geoms = as_props.maxGeometryCount > UINT32_MAX ? UINT32_MAX : (uint32_t)as_props.maxGeometryCount;
        dev->max_tlas_insts = as_props.maxInstanceCount > UINT32_MAX ? UINT32_MAX : (uint32_t)as_props.maxInstanceCount;
        dev->accel_scratch_align = as_props.minAccelerationStructureScratchOffsetAlignment
                                 ? as_props.minAccelerationStructureScratchOffsetAlignment : 256u;
    }

    dev->has_f16 = f12.shaderFloat16 != 0;
    dev->has_extended_storage_formats = f2.features.shaderStorageImageExtendedFormats != 0;
    dev->has_bc = f2.features.textureCompressionBC != 0;
    dev->has_etc2 = f2.features.textureCompressionETC2 != 0;
    dev->has_astc = f2.features.textureCompressionASTC_LDR != 0;
    dev->has_depth_clamp = f2.features.depthClamp != 0;
    dev->has_anisotropy = f2.features.samplerAnisotropy != 0;
    dev->has_multi_draw_indirect = f2.features.multiDrawIndirect != 0;
    dev->has_subgroups = sg_props.subgroupSize >= 4 &&
        (sg_props.supportedOperations & (VK_SUBGROUP_FEATURE_BASIC_BIT | VK_SUBGROUP_FEATURE_ARITHMETIC_BIT |
                                         VK_SUBGROUP_FEATURE_BALLOT_BIT)) ==
        (VK_SUBGROUP_FEATURE_BASIC_BIT | VK_SUBGROUP_FEATURE_ARITHMETIC_BIT | VK_SUBGROUP_FEATURE_BALLOT_BIT);

    VkFormatProperties fp_r32, fp_rg11;
    dev->vk.GetPhysicalDeviceFormatProperties(best_pd, VK_FORMAT_R32_SFLOAT, &fp_r32);
    dev->vk.GetPhysicalDeviceFormatProperties(best_pd, VK_FORMAT_B10G11R11_UFLOAT_PACK32, &fp_rg11);
    dev->has_float32_filter = (fp_r32.optimalTilingFeatures & VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT) != 0;
    dev->has_rg11b10_render = (fp_rg11.optimalTilingFeatures & VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT) != 0;

    dev->has_ray_maps = f12.shaderSampledImageArrayNonUniformIndexing && f12.descriptorBindingPartiallyBound &&
                        f12.runtimeDescriptorArray;
    if (dev->has_ray_maps) {
        uint32_t max_imgs = dev->props.limits.maxPerStageDescriptorSampledImages;
        uint32_t max_samps = dev->props.limits.maxPerStageDescriptorSamplers;
        if (max_samps >= VK_MAP_SAMPLERS && max_imgs > VK_MAP_SAMPLERS) {
            uint32_t cap = max_imgs > 4096 ? 4096 : max_imgs;
            dev->ray_maps_slots = (cap - VK_MAP_SAMPLERS) / 2;
        } else {
            dev->has_ray_maps = false;
        }
    }

    const char *en_exts[8];
    uint32_t en_ext_count = 0;
    if (host->surface) {
        if (!has_ext(dex, dex_count, "VK_KHR_swapchain")) { free(dex); goto fail; }
        en_exts[en_ext_count++] = "VK_KHR_swapchain";
    }
    if (dev->has_hw_rt) {
        en_exts[en_ext_count++] = "VK_KHR_acceleration_structure";
        en_exts[en_ext_count++] = "VK_KHR_ray_query";
        en_exts[en_ext_count++] = "VK_KHR_deferred_host_operations";
    }
    free(dex);

    // Enable supported features cleanly.
    VkPhysicalDeviceRayQueryFeaturesKHR en_rq = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_RAY_QUERY_FEATURES_KHR,
        .rayQuery = VK_TRUE};
    VkPhysicalDeviceAccelerationStructureFeaturesKHR en_as = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR,
        .pNext = &en_rq,
        .accelerationStructure = VK_TRUE};
    VkPhysicalDeviceVulkan13Features en_f13 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
        .pNext = dev->has_hw_rt ? (void *)&en_as : NULL,
        .synchronization2 = VK_TRUE,
        .dynamicRendering = VK_TRUE,
        .maintenance4 = f13.maintenance4,
    };
    VkPhysicalDeviceVulkan12Features en_f12 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
        .pNext = &en_f13,
        .shaderFloat16 = f12.shaderFloat16,
        .descriptorIndexing = f12.descriptorIndexing,
        .shaderSampledImageArrayNonUniformIndexing = f12.shaderSampledImageArrayNonUniformIndexing,
        .descriptorBindingPartiallyBound = f12.descriptorBindingPartiallyBound,
        .runtimeDescriptorArray = f12.runtimeDescriptorArray,
        .bufferDeviceAddress = f12.bufferDeviceAddress,
        .timelineSemaphore = f12.timelineSemaphore,
        .hostQueryReset = f12.hostQueryReset,
        .scalarBlockLayout = f12.scalarBlockLayout,
    };
    VkPhysicalDeviceVulkan11Features en_f11 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
        .pNext = &en_f12,
        .storageBuffer16BitAccess = f11.storageBuffer16BitAccess,
    };
    VkPhysicalDeviceFeatures2 en_f2 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
        .pNext = &en_f11,
        .features = {
            .robustBufferAccess = f2.features.robustBufferAccess,
            .independentBlend = f2.features.independentBlend,
            .multiDrawIndirect = f2.features.multiDrawIndirect,
            .depthClamp = f2.features.depthClamp,
            .depthBiasClamp = f2.features.depthBiasClamp,
            .samplerAnisotropy = f2.features.samplerAnisotropy,
            .textureCompressionBC = f2.features.textureCompressionBC,
            .textureCompressionETC2 = f2.features.textureCompressionETC2,
            .textureCompressionASTC_LDR = f2.features.textureCompressionASTC_LDR,
            .fragmentStoresAndAtomics = f2.features.fragmentStoresAndAtomics,
            .imageCubeArray = f2.features.imageCubeArray,
            .shaderStorageImageExtendedFormats = f2.features.shaderStorageImageExtendedFormats,
            .shaderStorageImageWriteWithoutFormat = f2.features.shaderStorageImageWriteWithoutFormat,
            .shaderStorageImageReadWithoutFormat = f2.features.shaderStorageImageReadWithoutFormat,
            .shaderInt64 = f2.features.shaderInt64,
        },
    };

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = best_qf,
        .queueCount = 1,
        .pQueuePriorities = &prio,
    };
    VkDeviceCreateInfo dci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = &en_f2,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &qci,
        .enabledExtensionCount = en_ext_count,
        .ppEnabledExtensionNames = en_exts,
    };
    if (dev->vk.CreateDevice(best_pd, &dci, NULL, &dev->device) != VK_SUCCESS) goto fail;
    if (!load_device_procs(dev)) goto fail;

    dev->vk.GetDeviceQueue(dev->device, best_qf, 0, &q->queue);
    VkCommandPoolCreateInfo cpci = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
        .queueFamilyIndex = best_qf,
    };
    if (dev->vk.CreateCommandPool(dev->device, &cpci, NULL, &q->cmd_pool) != VK_SUCCESS) goto fail;

    open_pipeline_cache(dev);
    return host;

fail:
    sgl_host_gpu_close(VK_HANDLE(host));
    return NULL;
}

uint64_t sgl_host_gpu_open_headless(void) { return VK_HANDLE(create_host(0, NULL, 0)); }
uint64_t sgl_host_gpu_open_metal_layer(void *layer) { (void)layer; return 0; }
uint64_t sgl_host_gpu_open_xlib(void *dpy, uint64_t win) { return VK_HANDLE(create_host(1, dpy, win)); }
uint64_t sgl_host_gpu_open_wayland(void *dpy, void *surf) { return VK_HANDLE(create_host(2, dpy, (uint64_t)(uintptr_t)surf)); }
uint64_t sgl_host_gpu_open_win32(void *hinst, void *hwnd) { return VK_HANDLE(create_host(3, hinst, (uint64_t)(uintptr_t)hwnd)); }

static void destroy_swapchain(SglVkHost *host) {
    if (!host || !host->dev) return;
    SglVkDevice *dev = host->dev;
    if (host->swap_images) {
        sgl_vk_queue_reclaim(host->queue);
        for (uint32_t i = 0; i < host->swap_count; ++i) {
            SglVkSwapImage *img = &host->swap_images[i];
            sgl_vk_release_obj(img->view);
            sgl_vk_release_obj(img->tex);
            if (img->img_avail) dev->vk.DestroySemaphore(dev->device, img->img_avail, NULL);
            if (img->render_done) dev->vk.DestroySemaphore(dev->device, img->render_done, NULL);
        }
        free(host->swap_images);
        host->swap_images = NULL;
    }
    host->swap_count = 0;
    if (host->swapchain && dev->vk.DestroySwapchainKHR) {
        dev->vk.DestroySwapchainKHR(dev->device, host->swapchain, NULL);
        host->swapchain = VK_NULL_HANDLE;
    }
    host->acquire_slot = 0;
    host->image_acquired = false;
    host->present_result = VK_SUCCESS;
}

void sgl_vk_queue_reclaim(SglVkQueue *q) {
    SglVkDevice *dev = q->dev;
    while (q->retired_head) {
        SglVkRetired *r = q->retired_head;
        VkResult status = dev->vk.GetFenceStatus(dev->device, r->fence);
        if (status == VK_NOT_READY) break;
        if (status != VK_SUCCESS) {
            sgl_vk_fail(dev, "vkGetFenceStatus failed");
            // DEVICE_LOST permits retiring this fence. Query each later
            // submission separately before releasing its resources.
            if (status != VK_ERROR_DEVICE_LOST) break;
        }
        q->retired_head = r->next;
        if (!q->retired_head) q->retired_tail = NULL;
        q->completed++;
        if (r->tracked) atomic_fetch_sub(&q->in_flight, 1);
        for (size_t i = 0; i < r->ref_count; ++i) sgl_vk_release_obj(r->refs[i]);
        free(r->refs);
        if (r->cmd) dev->vk.FreeCommandBuffers(dev->device, q->cmd_pool, 1, &r->cmd);
        for (SglVkUploadPage *p = q->pages; p; p = p->next)
            if (p->owner_fence == r->fence) p->owner_fence = VK_NULL_HANDLE;
        dev->vk.DestroyFence(dev->device, r->fence, NULL);
        free(r);
    }
}

void sgl_host_gpu_close(uint64_t h) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host) return;
    SglVkDevice *dev = host->dev;
    SglVkQueue *q = host->queue;
    if (dev && dev->device) {
        if (host->frame_active) sgl_host_surface_end_frame(h, 0, NULL, NULL, NULL);
        sgl_host_gpu_poll(h, 1);
        dev->vk.DeviceWaitIdle(dev->device);
        sgl_vk_queue_reclaim(q);
        for (int i = 0; i < SGL_HOST_TIMING_SLOTS; ++i) {
            if (host->ring[i].pool) dev->vk.DestroyQueryPool(dev->device, host->ring[i].pool, NULL);
        }
        destroy_swapchain(host);
        if (dev->accel_scratch) dev->vk.DestroyBuffer(dev->device, dev->accel_scratch, NULL);
        if (dev->accel_scratch_mem) dev->vk.FreeMemory(dev->device, dev->accel_scratch_mem, NULL);
        for (SglVkUploadPage *p = q->pages; p;) {
            SglVkUploadPage *next = p->next;
            if (p->mapped) dev->vk.UnmapMemory(dev->device, p->memory);
            if (p->buffer) dev->vk.DestroyBuffer(dev->device, p->buffer, NULL);
            if (p->memory) dev->vk.FreeMemory(dev->device, p->memory, NULL);
            free(p);
            p = next;
        }
        for (size_t i = 0; i < q->upload_ref_count; ++i) sgl_vk_release_obj(q->upload_refs[i]);
        free(q->upload_refs);
        if (q->upload_cmd) dev->vk.FreeCommandBuffers(dev->device, q->cmd_pool, 1, &q->upload_cmd);
        if (q->cmd_pool) dev->vk.DestroyCommandPool(dev->device, q->cmd_pool, NULL);
        save_pipeline_cache(dev);
        if (dev->cache) dev->vk.DestroyPipelineCache(dev->device, dev->cache, NULL);
        dev->vk.DestroyDevice(dev->device, NULL);
    }
    if (dev && dev->instance) {
        if (host->surface && dev->vk.DestroySurfaceKHR)
            dev->vk.DestroySurfaceKHR(dev->instance, host->surface, NULL);
        if (dev->debug_messenger)
            dev->vk.DestroyDebugUtilsMessengerEXT(dev->instance, dev->debug_messenger, NULL);
        dev->vk.DestroyInstance(dev->instance, NULL);
    }
    if (dev) {
        sgl_mutex_destroy(&dev->lock);
        free(dev);
    }
    free(host->timing_results);
    free(q);
    free(host);
}

uint64_t sgl_host_gpu_device(uint64_t h) { return h ? VK_HANDLE(VK_OBJ(SglVkHost, h)->dev) : 0; }
uint64_t sgl_host_gpu_queue(uint64_t h) { return h ? VK_HANDLE(VK_OBJ(SglVkHost, h)->queue) : 0; }
int32_t sgl_host_gpu_error(uint64_t h) { return !h || atomic_load(&VK_OBJ(SglVkHost, h)->dev->failed); }
void sgl_host_gpu_clear_error(uint64_t h) { if (h) atomic_store(&VK_OBJ(SglVkHost, h)->dev->failed, false); }
int32_t sgl_host_gpu_has_timestamps(uint64_t h) { return h && VK_OBJ(SglVkHost, h)->dev->has_timestamps; }
float sgl_host_gpu_timestamp_period(uint64_t h) { return h ? VK_OBJ(SglVkHost, h)->dev->timestamp_period : 0.0f; }
uint32_t sgl_host_gpu_max_texture_2d(uint64_t h) { return (uint32_t)sgl_limit(sgl_host_gpu_device(h), 0); }
void sgl_host_capture_start(uint64_t h) { (void)h; }
void sgl_host_capture_stop(uint64_t h) { (void)h; }

uint64_t sgl_host_now_ns(void) {
#ifdef _WIN32
    LARGE_INTEGER freq, now;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&now);
    return sgl_qpc_ns((uint64_t)now.QuadPart, (uint64_t)freq.QuadPart);
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
#endif
}

static VkFence submit_cmd(SglVkQueue *q, VkCommandBuffer cmd, SglVkObj **refs, size_t ref_count,
                          VkSemaphore wait_sem, VkSemaphore sig_sem, bool tracked) {
    SglVkDevice *dev = q->dev;
    sgl_vk_queue_reclaim(q);
    if (atomic_load(&dev->failed)) return VK_NULL_HANDLE;
    SglVkRetired *ret = calloc(1, sizeof(*ret));
    if (!ret) {
        sgl_vk_fail(dev, "submission allocation failed");
        return VK_NULL_HANDLE;
    }
    VkFenceCreateInfo fci = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VkFence fence = VK_NULL_HANDLE;
    if (dev->vk.CreateFence(dev->device, &fci, NULL, &fence) != VK_SUCCESS) {
        free(ret);
        sgl_vk_fail(dev, "fence creation failed");
        return VK_NULL_HANDLE;
    }
    VkPipelineStageFlags wait_stage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
    VkSubmitInfo si = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .waitSemaphoreCount = wait_sem ? 1u : 0u,
        .pWaitSemaphores = wait_sem ? &wait_sem : NULL,
        .pWaitDstStageMask = wait_sem ? &wait_stage : NULL,
        .commandBufferCount = cmd ? 1u : 0u,
        .pCommandBuffers = cmd ? &cmd : NULL,
        .signalSemaphoreCount = sig_sem ? 1u : 0u,
        .pSignalSemaphores = sig_sem ? &sig_sem : NULL,
    };
    if (dev->vk.QueueSubmit(q->queue, 1, &si, fence) != VK_SUCCESS) {
        free(ret);
        dev->vk.DestroyFence(dev->device, fence, NULL);
        sgl_vk_fail(dev, "vkQueueSubmit failed");
        return VK_NULL_HANDLE;
    }
    if (tracked) atomic_fetch_add(&q->in_flight, 1);
    ret->fence = fence;
    ret->cmd = cmd;
    ret->refs = refs;
    ret->ref_count = ref_count;
    ret->tracked = tracked;
    if (q->retired_tail) q->retired_tail->next = ret;
    else q->retired_head = ret;
    q->retired_tail = ret;
    q->submitted++;
    return fence;
}

void sgl_vk_queue_flush_uploads(SglVkQueue *q) {
    if (!q || !q->upload_cmd) return;
    SglVkDevice *dev = q->dev;
    sgl_vk_memory_barrier(dev, q->upload_cmd);
    VkCommandBuffer cmd = q->upload_cmd;
    SglVkObj **refs = q->upload_refs;
    size_t ref_count = q->upload_ref_count;
    q->upload_cmd = VK_NULL_HANDLE;
    q->upload_refs = NULL;
    q->upload_ref_count = 0;
    q->upload_ref_cap = 0;
    VkFence f = VK_NULL_HANDLE;
    if (dev->vk.EndCommandBuffer(cmd) != VK_SUCCESS)
        sgl_vk_fail(dev, "upload EndCommandBuffer failed");
    else
        f = submit_cmd(q, cmd, refs, ref_count, VK_NULL_HANDLE, VK_NULL_HANDLE, false);
    if (!f) {
        dev->vk.FreeCommandBuffers(dev->device, q->cmd_pool, 1, &cmd);
        for (size_t i = 0; i < ref_count; ++i) sgl_vk_release_obj(refs[i]);
        free(refs);
    }
    for (SglVkUploadPage *p = q->pages; p; p = p->next)
        if (p->owner_fence == (VkFence)(uintptr_t)1) p->owner_fence = f;
    q->current_page = NULL;
}

void sgl_host_gpu_poll(uint64_t h, int32_t wait) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host) return;
    SglVkQueue *q = host->queue;
    if (wait) {
        sgl_vk_queue_flush_uploads(q);
        if (host->dev->vk.QueueWaitIdle(q->queue) != VK_SUCCESS)
            sgl_vk_fail(host->dev, "vkQueueWaitIdle failed");
    }
    sgl_vk_queue_reclaim(q);
}

uint64_t sgl_host_encoder_new(uint64_t h) {
    if (sgl_host_gpu_error(h)) return 0;
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    SglVkDevice *dev = host->dev;
    SglVkEncoder *enc = calloc(1, sizeof(*enc));
    if (!enc) return 0;
    enc->dev = dev;
    enc->queue = host->queue;
    VkCommandBufferAllocateInfo ai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = host->queue->cmd_pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    if (dev->vk.AllocateCommandBuffers(dev->device, &ai, &enc->cmd) != VK_SUCCESS) {
        free(enc);
        return sgl_vk_fail(dev, "command buffer allocation failed");
    }
    VkCommandBufferBeginInfo bi = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    if (dev->vk.BeginCommandBuffer(enc->cmd, &bi) != VK_SUCCESS) {
        dev->vk.FreeCommandBuffers(dev->device, host->queue->cmd_pool, 1, &enc->cmd);
        free(enc);
        return sgl_vk_fail(dev, "BeginCommandBuffer failed");
    }
    return VK_HANDLE(enc);
}

void sgl_host_encoder_drop(uint64_t e) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, e);
    if (!enc) return;
    if (enc->cmd) enc->dev->vk.FreeCommandBuffers(enc->dev->device, enc->queue->cmd_pool, 1, &enc->cmd);
    for (size_t i = 0; i < enc->ref_count; ++i) sgl_vk_release_obj(enc->refs[i]);
    free(enc->refs);
    free(enc);
}

static int32_t submit_encoder(uint64_t h, uint64_t e, VkSemaphore wait_sem, VkSemaphore sig_sem, bool tracked) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, e);
    if (!enc) return 0;
    if (!host || sgl_host_gpu_error(h)) {
        sgl_host_encoder_drop(e);
        return 0;
    }
    sgl_vk_queue_flush_uploads(host->queue);
    if (enc->dev->vk.EndCommandBuffer(enc->cmd) != VK_SUCCESS) {
        sgl_vk_fail(enc->dev, "EndCommandBuffer failed");
        sgl_host_encoder_drop(e);
        return 0;
    }
    if (sgl_host_gpu_error(h) ||
        !submit_cmd(host->queue, enc->cmd, enc->refs, enc->ref_count, wait_sem, sig_sem, tracked)) {
        sgl_host_encoder_drop(e);
        return 0;
    }
    free(enc);
    return 1;
}

int32_t sgl_host_encoder_submit(uint64_t h, uint64_t e) {
    return submit_encoder(h, e, VK_NULL_HANDLE, VK_NULL_HANDLE, false);
}

int32_t sgl_host_encoder_submit_tracked(uint64_t h, uint64_t e) {
    return submit_encoder(h, e, VK_NULL_HANDLE, VK_NULL_HANDLE, true);
}

uint32_t sgl_host_queue_track(uint64_t h) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || sgl_host_gpu_error(h)) return 0;
    sgl_vk_queue_flush_uploads(host->queue);
    if (!submit_cmd(host->queue, VK_NULL_HANDLE, NULL, 0, VK_NULL_HANDLE, VK_NULL_HANDLE, true))
        return 0;
    return atomic_load(&host->queue->in_flight);
}

uint32_t sgl_host_queue_in_flight(uint64_t h) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host) return 0;
    sgl_vk_queue_reclaim(host->queue);
    return atomic_load(&host->queue->in_flight);
}

int32_t sgl_host_read_buffer(uint64_t h, uint64_t buffer, uint64_t size, uint8_t *dst, size_t length) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    SglVkBuffer *src = VK_OBJ(SglVkBuffer, buffer);
    if (!host || !src || !dst || !size || size > length || size > src->size) return 0;
    if (src->mapped) {
        sgl_host_gpu_poll(h, 1);
        if (sgl_host_gpu_error(h)) return 0;
        memcpy(dst, src->mapped, (size_t)size);
        return 1;
    }
    uint64_t staging = sgl_buffer(VK_HANDLE(host->dev), size, 1 /* MAP_READ */ | 8 /* COPY_DST */);
    if (!staging) return 0;
    uint64_t enc = sgl_host_encoder_new(h);
    if (!enc) { sgl_release(1, staging); return 0; }
    sgl_copy_buffer(enc, buffer, 0, staging, 0, size);
    int32_t ok = sgl_host_encoder_submit(h, enc);
    if (ok) {
        sgl_host_gpu_poll(h, 1);
        ok = !sgl_host_gpu_error(h);
        if (ok) memcpy(dst, VK_OBJ(SglVkBuffer, staging)->mapped, (size_t)size);
    }
    sgl_release(1, staging);
    return ok;
}

// 4-slot async timestamp ring
int32_t sgl_host_timing_init(uint64_t h, uint32_t cap) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || !cap || !host->dev->has_timestamps) return 0;
    SglVkDevice *dev = host->dev;
    if (host->timing_capacity) sgl_host_gpu_poll(h, 1);
    if (sgl_host_gpu_error(h)) return 0;
    host->timing_first = host->timing_busy = 0;
    host->timing_capacity = 0;
    free(host->timing_results);
    host->timing_results = calloc(cap, sizeof(*host->timing_results));
    if (!host->timing_results) return 0;
    for (int i = 0; i < SGL_HOST_TIMING_SLOTS; ++i) {
        if (host->ring[i].pool) dev->vk.DestroyQueryPool(dev->device, host->ring[i].pool, NULL);
        host->ring[i] = (SglVkTimingSlot){0};
        VkQueryPoolCreateInfo qci = {
            .sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = VK_QUERY_TYPE_TIMESTAMP,
            .queryCount = cap,
        };
        if (dev->vk.CreateQueryPool(dev->device, &qci, NULL, &host->ring[i].pool) != VK_SUCCESS) {
            sgl_vk_fail(dev, "timestamp query pool creation failed");
            return 0;
        }
    }
    host->timing_capacity = cap;
    return 1;
}

int32_t sgl_host_timing_poll(uint64_t h) {
    sgl_host_gpu_poll(h, 0);
    return !sgl_host_gpu_error(h);
}

int32_t sgl_host_timing_wait(uint64_t h) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (sgl_host_gpu_error(h) || !host->timing_busy) return 0;
    SglVkQueue *q = host->queue;
    uint64_t target = host->ring[host->timing_first].submission;
    if (target <= q->completed) return 1;
    // Each submission (including uploads) owns a fence until reclaimed in order.
    SglVkRetired *r = q->retired_head;
    for (uint64_t serial = q->completed + 1; r && serial < target; ++serial)
        r = r->next;
    if (!r) return sgl_vk_fail(host->dev, "missing timing submission fence");
    // Vulkan fence signal order includes earlier fence signals on this queue,
    // so waiting for the target also covers all preceding upload fences.
    if (host->dev->vk.WaitForFences(host->dev->device, 1, &r->fence, VK_TRUE, UINT64_MAX) != VK_SUCCESS)
        return sgl_vk_fail(host->dev, "vkWaitForFences failed for timing submission");
    sgl_vk_queue_reclaim(q);
    return target <= q->completed && !sgl_host_gpu_error(h);
}

uint64_t sgl_host_timing_acquire(uint64_t h, uint32_t *out_slot) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || !host->timing_capacity || host->timing_busy == SGL_HOST_TIMING_SLOTS) return 0;
    uint32_t idx = (host->timing_first + host->timing_busy) % SGL_HOST_TIMING_SLOTS;
    // Optional passes may reserve timestamp pairs without recording a pass.
    // Reset every slot before the user's command buffer, including those gaps.
    if (!sgl_vk_begin_upload(host->queue)) return 0;
    host->dev->vk.CmdResetQueryPool(host->queue->upload_cmd, host->ring[idx].pool, 0, host->timing_capacity);
    if (out_slot) *out_slot = idx;
    return (uint64_t)(uintptr_t)host->ring[idx].pool;
}

void sgl_host_timing_mark_submitted(uint64_t h, uint32_t slot, uint32_t count) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || host->timing_busy == SGL_HOST_TIMING_SLOTS ||
        slot != (host->timing_first + host->timing_busy) % SGL_HOST_TIMING_SLOTS || !count ||
        count > host->timing_capacity || !host->queue->submitted) return;
    host->ring[slot].submission = host->queue->submitted;
    host->ring[slot].count = count;
    host->timing_busy++;
}

uint32_t sgl_host_timing_read(uint64_t h, uint32_t *out_slot, uint64_t *ticks, size_t max_ticks) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || !host->timing_busy) return 0;
    SglVkTimingSlot *slot = &host->ring[host->timing_first];
    sgl_vk_queue_reclaim(host->queue);
    if (slot->submission > host->queue->completed) return 0;
    uint32_t idx = host->timing_first;
    uint32_t n = slot->count;
    host->timing_busy--;
    host->timing_first = (idx + 1) % SGL_HOST_TIMING_SLOTS;
    if (out_slot) *out_slot = idx;
    if (sgl_host_gpu_error(h) || !ticks || max_ticks < n) return 0;
    VkResult vr = host->dev->vk.GetQueryPoolResults(
        host->dev->device, slot->pool, 0, n, n * sizeof(*host->timing_results),
        host->timing_results, sizeof(*host->timing_results),
        VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WITH_AVAILABILITY_BIT);
    if (vr != VK_SUCCESS && vr != VK_NOT_READY)
        return sgl_vk_fail(host->dev, "vkGetQueryPoolResults failed for timing submission");
    // The fence has signalled. An unavailable timestamp belongs to a skipped pass.
    for (uint32_t i = 0; i < n; ++i)
        ticks[i] = host->timing_results[i][1] ? host->timing_results[i][0] : 0;
    return n;
}

uint32_t sgl_host_timing_busy(uint64_t h) { return h ? VK_OBJ(SglVkHost, h)->timing_busy : 0; }

// Swapchain management (Xlib, Wayland, Win32)
static void destroy_swap_tex(void *p) { (void)p; }
static void destroy_swap_view(void *p) {
    SglVkView *v = (SglVkView *)p;
    if (v->view) v->hdr.dev->vk.DestroyImageView(v->hdr.dev->device, v->view, NULL);
    if (v->texture) sgl_vk_release_obj(v->texture);
}

int32_t sgl_host_surface_configure(uint64_t h, uint32_t w, uint32_t height, uint32_t fmt) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || host->frame_active || !host->surface || !w || !height || !host->dev->vk.CreateSwapchainKHR) return 0;
    SglVkDevice *dev = host->dev;
    dev->vk.DeviceWaitIdle(dev->device);
    destroy_swapchain(host);

    VkSurfaceCapabilitiesKHR caps;
    if (dev->vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(dev->phys, host->surface, &caps) != VK_SUCCESS) return 0;
    VkExtent2D extent = caps.currentExtent;
    if (extent.width == UINT32_MAX) {
        extent.width = w < caps.minImageExtent.width ? caps.minImageExtent.width
                     : (w > caps.maxImageExtent.width ? caps.maxImageExtent.width : w);
        extent.height = height < caps.minImageExtent.height ? caps.minImageExtent.height
                      : (height > caps.maxImageExtent.height ? caps.maxImageExtent.height : height);
    }
    if (!extent.width || !extent.height) return 0;

    VkFormat want = sgl_vk_format(fmt);
    uint32_t fc = 0;
    dev->vk.GetPhysicalDeviceSurfaceFormatsKHR(dev->phys, host->surface, &fc, NULL);
    VkSurfaceFormatKHR *fmts = fc ? calloc(fc, sizeof(*fmts)) : NULL;
    VkSurfaceFormatKHR chosen = {want ? want : VK_FORMAT_B8G8R8A8_UNORM, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR};
    if (fmts) {
        dev->vk.GetPhysicalDeviceSurfaceFormatsKHR(dev->phys, host->surface, &fc, fmts);
        if (fc) chosen = fmts[0];
        for (uint32_t i = 0; i < fc; ++i) {
            if (fmts[i].format == want && fmts[i].colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) {
                chosen = fmts[i];
                break;
            }
        }
        free(fmts);
    }

    uint32_t img_count = caps.minImageCount + 1;
    if (caps.maxImageCount && img_count > caps.maxImageCount) img_count = caps.maxImageCount;

    VkSwapchainCreateInfoKHR sci = {
        .sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
        .surface = host->surface,
        .minImageCount = img_count,
        .imageFormat = chosen.format,
        .imageColorSpace = chosen.colorSpace,
        .imageExtent = extent,
        .imageArrayLayers = 1,
        .imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT,
        .imageSharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .preTransform = caps.currentTransform,
        .compositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
        .presentMode = VK_PRESENT_MODE_FIFO_KHR,
        .clipped = VK_TRUE,
    };
    if (dev->vk.CreateSwapchainKHR(dev->device, &sci, NULL, &host->swapchain) != VK_SUCCESS) return 0;

    uint32_t n = 0;
    dev->vk.GetSwapchainImagesKHR(dev->device, host->swapchain, &n, NULL);
    VkImage *imgs = n ? calloc(n, sizeof(*imgs)) : NULL;
    host->swap_images = n ? calloc(n, sizeof(*host->swap_images)) : NULL;
    if (!imgs || !host->swap_images) { free(imgs); destroy_swapchain(host); return 0; }
    dev->vk.GetSwapchainImagesKHR(dev->device, host->swapchain, &n, imgs);

    host->swap_count = n;
    host->swap_w = extent.width;
    host->swap_h = extent.height;
    host->swap_fmt_code = fmt;
    host->swap_vk_fmt = chosen.format;

    VkSemaphoreCreateInfo sem = {.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
    for (uint32_t i = 0; i < n; ++i) {
        SglVkSwapImage *img = &host->swap_images[i];
        if (dev->vk.CreateSemaphore(dev->device, &sem, NULL, &img->img_avail) != VK_SUCCESS ||
            dev->vk.CreateSemaphore(dev->device, &sem, NULL, &img->render_done) != VK_SUCCESS) {
            free(imgs); destroy_swapchain(host); return 0;
        }
        SglVkTexture *t = calloc(1, sizeof(*t));
        SglVkView *v = calloc(1, sizeof(*v));
        if (!t || !v) { free(t); free(v); free(imgs); destroy_swapchain(host); return 0; }
        sgl_vk_obj_init(&t->hdr, 4, dev, destroy_swap_tex);
        t->image = imgs[i];
        t->width = extent.width;
        t->height = extent.height;
        t->depth = t->layers = t->mips = t->samples = 1;
        t->format = fmt;
        t->vk_format = chosen.format;
        t->full_aspect = VK_IMAGE_ASPECT_COLOR_BIT;
        t->owned_image = false;
        t->layout = VK_IMAGE_LAYOUT_UNDEFINED;

        VkImageViewCreateInfo ivci = {
            .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = imgs[i],
            .viewType = VK_IMAGE_VIEW_TYPE_2D,
            .format = chosen.format,
            .subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1},
        };
        if (dev->vk.CreateImageView(dev->device, &ivci, NULL, &v->view) != VK_SUCCESS) {
            sgl_vk_release_obj(t); free(v); free(imgs); destroy_swapchain(host); return 0;
        }
        sgl_vk_obj_init(&v->hdr, 3, dev, destroy_swap_view);
        sgl_vk_retain_obj(t);
        v->texture = t;
        v->dim = 1;
        v->layers = v->mips = 1;
        v->format = fmt;
        v->vk_format = chosen.format;
        v->vk_aspect = VK_IMAGE_ASPECT_COLOR_BIT;
        img->tex = t;
        img->view = v;
    }
    free(imgs);
    return 1;
}

int32_t sgl_host_surface_recreate_metal(uint64_t h, void *layer) { (void)h; (void)layer; return 0; }

static int32_t recreate_surface(uint64_t h, int kind, void *p0, uint64_t p1) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || !host->dev) return 0;
    SglVkDevice *dev = host->dev;
    if (host->frame_active) sgl_host_surface_end_frame(h, 0, NULL, NULL, NULL);
    dev->vk.DeviceWaitIdle(dev->device);
    destroy_swapchain(host);
    if (host->surface && dev->vk.DestroySurfaceKHR) {
        dev->vk.DestroySurfaceKHR(dev->instance, host->surface, NULL);
        host->surface = VK_NULL_HANDLE;
    }
    if (kind == 1 && dev->vk.CreateXlibSurfaceKHR) {
        SglVkXlibSurfaceCreateInfoKHR sci = {.sType = VK_STRUCTURE_TYPE_XLIB_SURFACE_CREATE_INFO_KHR, .dpy = p0, .window = (unsigned long)p1};
        return dev->vk.CreateXlibSurfaceKHR(dev->instance, &sci, NULL, &host->surface) == VK_SUCCESS;
    }
    if (kind == 2 && dev->vk.CreateWaylandSurfaceKHR) {
        SglVkWaylandSurfaceCreateInfoKHR sci = {.sType = VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR, .display = p0, .surface = (void *)(uintptr_t)p1};
        return dev->vk.CreateWaylandSurfaceKHR(dev->instance, &sci, NULL, &host->surface) == VK_SUCCESS;
    }
    if (kind == 3 && dev->vk.CreateWin32SurfaceKHR) {
        SglVkWin32SurfaceCreateInfoKHR sci = {.sType = VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR, .hinstance = p0, .hwnd = (void *)(uintptr_t)p1};
        return dev->vk.CreateWin32SurfaceKHR(dev->instance, &sci, NULL, &host->surface) == VK_SUCCESS;
    }
    return 0;
}

int32_t sgl_host_surface_recreate_xlib(uint64_t h, void *dpy, uint64_t win) { return recreate_surface(h, 1, dpy, win); }
int32_t sgl_host_surface_recreate_wayland(uint64_t h, void *dpy, void *surf) { return recreate_surface(h, 2, dpy, (uint64_t)(uintptr_t)surf); }
int32_t sgl_host_surface_recreate_win32(uint64_t h, void *hinst, void *hwnd) { return recreate_surface(h, 3, hinst, (uint64_t)(uintptr_t)hwnd); }

int32_t sgl_host_surface_begin_frame(uint64_t h, uint64_t *out_enc, uint64_t *out_view) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    if (!host || sgl_host_gpu_error(h) || !host->swapchain || host->frame_active) return -1;
    if (host->present_result == VK_ERROR_OUT_OF_DATE_KHR) return 2;
    if (host->present_result == VK_ERROR_SURFACE_LOST_KHR) return 3;
    if (host->present_result < 0) return -1;
    // A dropped encoder never consumes the acquisition. Retry on that image.
    if (!host->image_acquired) {
        SglVkSwapImage *slot = &host->swap_images[host->acquire_slot];
        sgl_vk_queue_reclaim(host->queue);
        if (sgl_host_gpu_error(h)) return -1;
        if (slot->acquire_submission > host->queue->completed) return 0;
        VkResult vr = host->dev->vk.AcquireNextImageKHR(
            host->dev->device, host->swapchain, 100000000ULL, slot->img_avail, VK_NULL_HANDLE, &host->swap_index);
        if (vr == VK_TIMEOUT || vr == VK_NOT_READY) return 0;
        if (vr == VK_ERROR_OUT_OF_DATE_KHR) return 2;
        if (vr == VK_ERROR_SURFACE_LOST_KHR) return 3;
        if (vr != VK_SUCCESS && vr != VK_SUBOPTIMAL_KHR) return -1;
        host->image_acquired = true;
    }

    uint64_t enc = sgl_host_encoder_new(h);
    if (!enc) return -1;
    SglVkSwapImage *img = &host->swap_images[host->swap_index];
    sgl_vk_transition_image(host->dev, VK_OBJ(SglVkEncoder, enc)->cmd, img->tex, img->tex->layout,
                            VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    host->frame_active = true;
    host->frame_encoder = enc;
    if (out_enc) *out_enc = enc;
    if (out_view) *out_view = VK_HANDLE(img->view);
    return 1;
}

void sgl_host_surface_end_frame(uint64_t h, int32_t present, uint32_t *submitted, uint32_t *presented, uint32_t *ok) {
    SglVkHost *host = VK_OBJ(SglVkHost, h);
    bool sent = false, shown = false;
    if (host && host->frame_active) {
        if (present) {
            SglVkEncoder *enc = VK_OBJ(SglVkEncoder, host->frame_encoder);
            SglVkSwapImage *img = &host->swap_images[host->swap_index];
            SglVkSwapImage *slot = &host->swap_images[host->acquire_slot];
            sgl_vk_transition_image(host->dev, enc->cmd, img->tex, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                                    VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
            // Waiting for this image's acquisition also retires its previous present wait.
            sent = submit_encoder(h, host->frame_encoder, slot->img_avail, img->render_done, false) != 0;
            if (sent) {
                slot->acquire_submission = host->queue->submitted;
                host->acquire_slot = (host->acquire_slot + 1) % host->swap_count;
                host->image_acquired = false;
                img->tex->layout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
                VkPresentInfoKHR pi = {
                    .sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
                    .waitSemaphoreCount = 1,
                    .pWaitSemaphores = &img->render_done,
                    .swapchainCount = 1,
                    .pSwapchains = &host->swapchain,
                    .pImageIndices = &host->swap_index,
                };
                VkResult vr = host->dev->vk.QueuePresentKHR(host->queue->queue, &pi);
                shown = (vr == VK_SUCCESS || vr == VK_SUBOPTIMAL_KHR);
                host->present_result = vr;
            }
        } else {
            sgl_host_encoder_drop(host->frame_encoder);
        }
        host->frame_encoder = 0;
        host->frame_active = false;
    }
    if (submitted) *submitted = sent;
    if (presented) *presented = shown;
    if (ok) *ok = !sgl_host_gpu_error(h) && (!present || sent);
}
