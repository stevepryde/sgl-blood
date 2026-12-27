// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct Vulkan 1.3 native GPU backend (Linux + Windows) for sgl.gpu / sgl.host.
#pragma once

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan_core.h>

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
typedef SRWLOCK SglMutex;
static inline void sgl_mutex_init(SglMutex *m) { InitializeSRWLock(m); }
static inline void sgl_mutex_destroy(SglMutex *m) { (void)m; }
static inline void sgl_mutex_lock(SglMutex *m) { AcquireSRWLockExclusive(m); }
static inline void sgl_mutex_unlock(SglMutex *m) { ReleaseSRWLockExclusive(m); }
#else
#include <pthread.h>
typedef pthread_mutex_t SglMutex;
static inline void sgl_mutex_init(SglMutex *m) { pthread_mutex_init(m, NULL); }
static inline void sgl_mutex_destroy(SglMutex *m) { pthread_mutex_destroy(m); }
static inline void sgl_mutex_lock(SglMutex *m) { pthread_mutex_lock(m); }
static inline void sgl_mutex_unlock(SglMutex *m) { pthread_mutex_unlock(m); }
#endif

#include "../../pkg/gpu/descriptors.h"
#include "../../pkg/gpu/driver.h"
#include "../../pkg/host/gpu_host.h"
#include "../slang/spirv.h"

// Platform WSI structs (stable Khronos ABI, avoids requiring X11/Wayland/Win32 headers everywhere).
#ifndef VK_STRUCTURE_TYPE_XLIB_SURFACE_CREATE_INFO_KHR
#define VK_STRUCTURE_TYPE_XLIB_SURFACE_CREATE_INFO_KHR ((VkStructureType)1000004000)
#endif
#ifndef VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR
#define VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR ((VkStructureType)1000006000)
#endif
#ifndef VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR
#define VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR ((VkStructureType)1000009000)
#endif

typedef struct SglVkXlibSurfaceCreateInfoKHR {
    VkStructureType sType;
    const void *pNext;
    VkFlags flags;
    void *dpy;
    unsigned long window;
} SglVkXlibSurfaceCreateInfoKHR;

typedef struct SglVkWaylandSurfaceCreateInfoKHR {
    VkStructureType sType;
    const void *pNext;
    VkFlags flags;
    void *display;
    void *surface;
} SglVkWaylandSurfaceCreateInfoKHR;

typedef struct SglVkWin32SurfaceCreateInfoKHR {
    VkStructureType sType;
    const void *pNext;
    VkFlags flags;
    void *hinstance;
    void *hwnd;
} SglVkWin32SurfaceCreateInfoKHR;

typedef VkResult (VKAPI_PTR *PFN_sglVkCreateXlibSurfaceKHR)(
    VkInstance, const SglVkXlibSurfaceCreateInfoKHR *, const VkAllocationCallbacks *, VkSurfaceKHR *);
typedef VkResult (VKAPI_PTR *PFN_sglVkCreateWaylandSurfaceKHR)(
    VkInstance, const SglVkWaylandSurfaceCreateInfoKHR *, const VkAllocationCallbacks *, VkSurfaceKHR *);
typedef VkResult (VKAPI_PTR *PFN_sglVkCreateWin32SurfaceKHR)(
    VkInstance, const SglVkWin32SurfaceCreateInfoKHR *, const VkAllocationCallbacks *, VkSurfaceKHR *);

enum {
    VK_MAX_GROUPS = 4,
    VK_MAX_ENTRIES = 64,
    VK_MAX_COLORS = 8,
    VK_MAP_SAMPLERS = 18,
};

typedef struct SglVkDevice SglVkDevice;
typedef struct SglVkQueue SglVkQueue;
typedef struct SglVkHost SglVkHost;
typedef struct SglVkEncoder SglVkEncoder;
typedef struct SglVkBuffer SglVkBuffer;
typedef struct SglVkTexture SglVkTexture;
typedef struct SglVkView SglVkView;
typedef struct SglVkSampler SglVkSampler;
typedef struct SglVkShader SglVkShader;
typedef struct SglVkLayout SglVkLayout;
typedef struct SglVkGroup SglVkGroup;
typedef struct SglVkRenderPipeline SglVkRenderPipeline;
typedef struct SglVkComputePipeline SglVkComputePipeline;
typedef struct SglVkBlas SglVkBlas;
typedef struct SglVkTlas SglVkTlas;

// Intrusive reference-counted header for all SGL resource handles.
typedef struct SglVkObj {
    _Atomic uint32_t refs;
    uint32_t kind;
    SglVkDevice *dev;
    void (*destroy)(void *self);
} SglVkObj;

static inline void sgl_vk_obj_init(SglVkObj *o, uint32_t kind, SglVkDevice *dev, void (*destroy)(void *)) {
    atomic_init(&o->refs, 1);
    o->kind = kind;
    o->dev = dev;
    o->destroy = destroy;
}

static inline void sgl_vk_retain_obj(void *p) {
    if (!p) return;
    SglVkObj *o = (SglVkObj *)p;
    atomic_fetch_add_explicit(&o->refs, 1, memory_order_relaxed);
}

static inline void sgl_vk_release_obj(void *p) {
    if (!p) return;
    SglVkObj *o = (SglVkObj *)p;
    if (atomic_fetch_sub_explicit(&o->refs, 1, memory_order_acq_rel) == 1) {
        if (o->destroy) o->destroy(p);
        free(p);
    }
}

#define VK_OBJ(type, h) ((type *)(uintptr_t)(h))
#define VK_HANDLE(p) ((uint64_t)(uintptr_t)(p))

// Dynamic Vulkan function table loaded per instance/device.
typedef struct SglVkApi {
    PFN_vkGetInstanceProcAddr GetInstanceProcAddr;
    PFN_vkGetDeviceProcAddr GetDeviceProcAddr;
    PFN_vkEnumerateInstanceVersion EnumerateInstanceVersion;
    PFN_vkEnumerateInstanceExtensionProperties EnumerateInstanceExtensionProperties;
    PFN_vkCreateInstance CreateInstance;
    PFN_vkDestroyInstance DestroyInstance;
    PFN_vkCreateDebugUtilsMessengerEXT CreateDebugUtilsMessengerEXT;
    PFN_vkDestroyDebugUtilsMessengerEXT DestroyDebugUtilsMessengerEXT;
    PFN_vkEnumeratePhysicalDevices EnumeratePhysicalDevices;
    PFN_vkGetPhysicalDeviceProperties GetPhysicalDeviceProperties;
    PFN_vkGetPhysicalDeviceProperties2 GetPhysicalDeviceProperties2;
    PFN_vkGetPhysicalDeviceFeatures2 GetPhysicalDeviceFeatures2;
    PFN_vkGetPhysicalDeviceMemoryProperties GetPhysicalDeviceMemoryProperties;
    PFN_vkGetPhysicalDeviceQueueFamilyProperties GetPhysicalDeviceQueueFamilyProperties;
    PFN_vkGetPhysicalDeviceFormatProperties GetPhysicalDeviceFormatProperties;
    PFN_vkEnumerateDeviceExtensionProperties EnumerateDeviceExtensionProperties;
    PFN_vkCreateDevice CreateDevice;
    PFN_vkDestroyDevice DestroyDevice;
    PFN_vkGetDeviceQueue GetDeviceQueue;
    PFN_vkDeviceWaitIdle DeviceWaitIdle;
    PFN_vkQueueWaitIdle QueueWaitIdle;
    PFN_vkQueueSubmit QueueSubmit;
    PFN_vkAllocateMemory AllocateMemory;
    PFN_vkFreeMemory FreeMemory;
    PFN_vkMapMemory MapMemory;
    PFN_vkUnmapMemory UnmapMemory;
    PFN_vkCreateBuffer CreateBuffer;
    PFN_vkDestroyBuffer DestroyBuffer;
    PFN_vkGetBufferMemoryRequirements GetBufferMemoryRequirements;
    PFN_vkBindBufferMemory BindBufferMemory;
    PFN_vkGetBufferDeviceAddress GetBufferDeviceAddress;
    PFN_vkCreateImage CreateImage;
    PFN_vkDestroyImage DestroyImage;
    PFN_vkGetImageMemoryRequirements GetImageMemoryRequirements;
    PFN_vkBindImageMemory BindImageMemory;
    PFN_vkCreateImageView CreateImageView;
    PFN_vkDestroyImageView DestroyImageView;
    PFN_vkCreateSampler CreateSampler;
    PFN_vkDestroySampler DestroySampler;
    PFN_vkCreateShaderModule CreateShaderModule;
    PFN_vkDestroyShaderModule DestroyShaderModule;
    PFN_vkCreateDescriptorSetLayout CreateDescriptorSetLayout;
    PFN_vkDestroyDescriptorSetLayout DestroyDescriptorSetLayout;
    PFN_vkCreateDescriptorPool CreateDescriptorPool;
    PFN_vkDestroyDescriptorPool DestroyDescriptorPool;
    PFN_vkAllocateDescriptorSets AllocateDescriptorSets;
    PFN_vkUpdateDescriptorSets UpdateDescriptorSets;
    PFN_vkCreatePipelineLayout CreatePipelineLayout;
    PFN_vkDestroyPipelineLayout DestroyPipelineLayout;
    PFN_vkCreatePipelineCache CreatePipelineCache;
    PFN_vkDestroyPipelineCache DestroyPipelineCache;
    PFN_vkGetPipelineCacheData GetPipelineCacheData;
    PFN_vkCreateGraphicsPipelines CreateGraphicsPipelines;
    PFN_vkCreateComputePipelines CreateComputePipelines;
    PFN_vkDestroyPipeline DestroyPipeline;
    PFN_vkCreateCommandPool CreateCommandPool;
    PFN_vkDestroyCommandPool DestroyCommandPool;
    PFN_vkResetCommandPool ResetCommandPool;
    PFN_vkAllocateCommandBuffers AllocateCommandBuffers;
    PFN_vkFreeCommandBuffers FreeCommandBuffers;
    PFN_vkBeginCommandBuffer BeginCommandBuffer;
    PFN_vkEndCommandBuffer EndCommandBuffer;
    PFN_vkResetCommandBuffer ResetCommandBuffer;
    PFN_vkCreateFence CreateFence;
    PFN_vkDestroyFence DestroyFence;
    PFN_vkWaitForFences WaitForFences;
    PFN_vkGetFenceStatus GetFenceStatus;
    PFN_vkResetFences ResetFences;
    PFN_vkCreateSemaphore CreateSemaphore;
    PFN_vkDestroySemaphore DestroySemaphore;
    PFN_vkCreateQueryPool CreateQueryPool;
    PFN_vkDestroyQueryPool DestroyQueryPool;
    PFN_vkGetQueryPoolResults GetQueryPoolResults;
    PFN_vkCmdResetQueryPool CmdResetQueryPool;
    PFN_vkCmdWriteTimestamp2 CmdWriteTimestamp2;
    PFN_vkCmdPipelineBarrier2 CmdPipelineBarrier2;
    PFN_vkCmdCopyBuffer CmdCopyBuffer;
    PFN_vkCmdFillBuffer CmdFillBuffer;
    PFN_vkCmdCopyBufferToImage CmdCopyBufferToImage;
    PFN_vkCmdCopyImageToBuffer CmdCopyImageToBuffer;
    PFN_vkCmdCopyImage CmdCopyImage;
    PFN_vkCmdBeginRendering CmdBeginRendering;
    PFN_vkCmdEndRendering CmdEndRendering;
    PFN_vkCmdBindPipeline CmdBindPipeline;
    PFN_vkCmdBindDescriptorSets CmdBindDescriptorSets;
    PFN_vkCmdBindVertexBuffers CmdBindVertexBuffers;
    PFN_vkCmdBindIndexBuffer CmdBindIndexBuffer;
    PFN_vkCmdSetViewport CmdSetViewport;
    PFN_vkCmdSetScissor CmdSetScissor;
    PFN_vkCmdSetStencilReference CmdSetStencilReference;
    PFN_vkCmdSetBlendConstants CmdSetBlendConstants;
    PFN_vkCmdDraw CmdDraw;
    PFN_vkCmdDrawIndexed CmdDrawIndexed;
    PFN_vkCmdDrawIndirect CmdDrawIndirect;
    PFN_vkCmdDrawIndexedIndirect CmdDrawIndexedIndirect;
    PFN_vkCmdDispatch CmdDispatch;
    PFN_vkCmdDispatchIndirect CmdDispatchIndirect;
    // WSI
    PFN_vkDestroySurfaceKHR DestroySurfaceKHR;
    PFN_vkGetPhysicalDeviceSurfaceSupportKHR GetPhysicalDeviceSurfaceSupportKHR;
    PFN_vkGetPhysicalDeviceSurfaceCapabilitiesKHR GetPhysicalDeviceSurfaceCapabilitiesKHR;
    PFN_vkGetPhysicalDeviceSurfaceFormatsKHR GetPhysicalDeviceSurfaceFormatsKHR;
    PFN_vkGetPhysicalDeviceSurfacePresentModesKHR GetPhysicalDeviceSurfacePresentModesKHR;
    PFN_vkCreateSwapchainKHR CreateSwapchainKHR;
    PFN_vkDestroySwapchainKHR DestroySwapchainKHR;
    PFN_vkGetSwapchainImagesKHR GetSwapchainImagesKHR;
    PFN_vkAcquireNextImageKHR AcquireNextImageKHR;
    PFN_vkQueuePresentKHR QueuePresentKHR;
    PFN_sglVkCreateXlibSurfaceKHR CreateXlibSurfaceKHR;
    PFN_sglVkCreateWaylandSurfaceKHR CreateWaylandSurfaceKHR;
    PFN_sglVkCreateWin32SurfaceKHR CreateWin32SurfaceKHR;
    // Optional HW RT (VK_KHR_acceleration_structure)
    PFN_vkCreateAccelerationStructureKHR CreateAccelerationStructureKHR;
    PFN_vkDestroyAccelerationStructureKHR DestroyAccelerationStructureKHR;
    PFN_vkGetAccelerationStructureBuildSizesKHR GetAccelerationStructureBuildSizesKHR;
    PFN_vkGetAccelerationStructureDeviceAddressKHR GetAccelerationStructureDeviceAddressKHR;
    PFN_vkCmdBuildAccelerationStructuresKHR CmdBuildAccelerationStructuresKHR;
    PFN_vkCmdWriteAccelerationStructuresPropertiesKHR CmdWriteAccelerationStructuresPropertiesKHR;
    PFN_vkCmdCopyAccelerationStructureKHR CmdCopyAccelerationStructureKHR;
} SglVkApi;

typedef struct SglVkRetired {
    VkFence fence;
    VkCommandBuffer cmd;
    SglVkObj **refs;
    size_t ref_count;
    bool tracked;
    struct SglVkRetired *next;
} SglVkRetired;

typedef struct SglVkUploadPage {
    VkBuffer buffer;
    VkDeviceMemory memory;
    uint8_t *mapped;
    uint64_t capacity;
    uint64_t used;
    VkFence owner_fence;
    struct SglVkUploadPage *next;
} SglVkUploadPage;

struct SglVkDevice {
    SglVkApi vk;
    void *loader_lib;
    VkInstance instance;
    VkDebugUtilsMessengerEXT debug_messenger;
    VkPhysicalDevice phys;
    VkDevice device;
    uint32_t queue_family;
    VkPhysicalDeviceProperties props;
    VkPhysicalDeviceMemoryProperties mem_props;
    VkPipelineCache cache;
    char cache_path[512];
    _Atomic bool failed;
    SglMutex lock;
    // Feature & limit flags
    bool pad_depth_only;
    bool has_timestamps;
    float timestamp_period;
    bool has_float32_filter;
    bool has_extended_storage_formats;
    bool has_f16;
    bool has_bc;
    bool has_etc2;
    bool has_astc;
    bool has_depth_clamp;
    bool has_anisotropy;
    bool has_multi_draw_indirect;
    bool has_subgroups;
    bool has_rg11b10_render;
    bool has_ray_maps;
    uint32_t ray_maps_slots;
    bool has_hw_rt;
    uint64_t max_buffer_size;
    uint32_t max_blas_prims;
    uint32_t max_blas_geoms;
    uint32_t max_tlas_insts;
    uint32_t accel_scratch_align;
    // Serial scratch buffer for acceleration structure builds
    VkBuffer accel_scratch;
    VkDeviceMemory accel_scratch_mem;
    uint64_t accel_scratch_size;
    VkDeviceAddress accel_scratch_addr;
    // Reference to queue for compaction / internal sync
    SglVkQueue *queue;
};

struct SglVkQueue {
    SglVkDevice *dev;
    VkQueue queue;
    VkCommandPool cmd_pool;
    // Deferred upload command buffer flushed before next user submit / poll
    VkCommandBuffer upload_cmd;
    SglVkUploadPage *pages;
    SglVkUploadPage *current_page;
    SglVkObj **upload_refs;
    size_t upload_ref_count;
    size_t upload_ref_cap;
    SglVkRetired *retired_head;
    SglVkRetired *retired_tail;
    // Retire in submission order so consumers can outlive the Vulkan fences.
    uint64_t submitted, completed;
    _Atomic uint32_t in_flight;
};

typedef struct SglVkTimingSlot {
    VkQueryPool pool;
    uint64_t submission;
    uint32_t count;
} SglVkTimingSlot;

typedef struct SglVkSwapImage {
    SglVkTexture *tex;
    SglVkView *view;
    VkSemaphore render_done; // Indexed by the acquired swapchain image.
    VkSemaphore img_avail;   // Indexed independently by the rotating acquire slot.
    uint64_t acquire_submission;
} SglVkSwapImage;

struct SglVkHost {
    SglVkDevice *dev;
    SglVkQueue *queue;
    SglVkTimingSlot ring[SGL_HOST_TIMING_SLOTS];
    uint64_t (*timing_results)[2]; // timestamp and Vulkan availability bit
    uint32_t timing_first, timing_busy, timing_capacity;
    // WSI swapchain
    VkSurfaceKHR surface;
    VkSwapchainKHR swapchain;
    uint32_t swap_w, swap_h, swap_fmt_code;
    VkFormat swap_vk_fmt;
    SglVkSwapImage *swap_images;
    uint32_t swap_count;
    uint32_t swap_index;
    uint32_t acquire_slot;
    VkResult present_result;
    bool image_acquired;
    bool frame_active;
    uint64_t frame_encoder;
};

struct SglVkBuffer {
    SglVkObj hdr;
    VkBuffer buffer;
    VkDeviceMemory memory;
    uint64_t size;
    uint32_t usage;
    void *mapped;
    VkDeviceAddress device_addr;
};

struct SglVkTexture {
    SglVkObj hdr;
    VkImage image;
    VkDeviceMemory memory; // VK_NULL_HANDLE for swapchain images
    uint32_t width, height, depth, layers, mips, format, samples, usage;
    VkFormat vk_format;
    VkImageAspectFlags full_aspect;
    bool is_3d;
    bool owned_image;
    VkImageLayout layout; // Stable layout between operations on owned textures.
};

struct SglVkView {
    SglVkObj hdr;
    SglVkTexture *texture;
    VkImageView view;
    uint32_t dim, base_layer, layers, base_mip, mips, format, aspect;
    VkFormat vk_format;
    VkImageAspectFlags vk_aspect;
};

struct SglVkSampler {
    SglVkObj hdr;
    VkSampler sampler;
};

typedef enum { SGL_VK_SPV, SGL_VK_SLANG } SglVkLang;

struct SglVkShader {
    SglVkObj hdr;
    uint8_t *source;
    size_t length;
    SglVkLang language;
};

typedef struct SglVkEntry {
    uint32_t binding;
    uint32_t format;
    uint32_t array_count;
    uint8_t visibility;
    uint8_t kind;
    VkDescriptorType desc_type;
    bool is_dynamic;
} SglVkEntry;

struct SglVkLayout {
    SglVkObj hdr;
    VkDescriptorSetLayout dsl;
    uint32_t count;
    uint32_t dynamics;
    bool is_ray_maps;
    SglVkEntry entries[VK_MAX_ENTRIES];
};

struct SglVkGroup {
    SglVkObj hdr;
    SglVkLayout *layout;
    VkDescriptorPool pool;
    VkDescriptorSet set;
    SglVkObj **refs;
    size_t ref_count;
    SglVkTlas *tlas;
};

struct SglVkRenderPipeline {
    SglVkObj hdr;
    VkPipelineLayout layout;
    VkPipeline pipeline;
    uint32_t group_count;
    uint32_t color_count;
    bool has_depth;
    bool has_stencil;
    bool has_bias;
    float bias_const;
    float bias_slope;
};

struct SglVkComputePipeline {
    SglVkObj hdr;
    VkPipelineLayout layout;
    VkPipeline pipeline;
    uint32_t group_count;
};

typedef struct SglVkPass {
    SglVkEncoder *enc;
    bool is_compute;
    bool active;
    uint32_t width, height;
    SglVkRenderPipeline *rpipe;
    SglVkComputePipeline *cpipe;
    SglVkGroup *groups[VK_MAX_GROUPS];
    uint32_t dyn_offsets[VK_MAX_GROUPS][VK_MAX_ENTRIES];
    uint32_t dyn_counts[VK_MAX_GROUPS];
    uint8_t dirty_groups;
    SglVkView *attachments[VK_MAX_COLORS * 2 + 1];
    VkImageLayout attachment_layouts[VK_MAX_COLORS * 2 + 1];
    uint32_t attachment_count;
    VkQueryPool query_pool;
    uint32_t query_end;
} SglVkPass;

struct SglVkEncoder {
    SglVkDevice *dev;
    SglVkQueue *queue;
    VkCommandBuffer cmd;
    SglVkObj **refs;
    size_t ref_count;
    size_t ref_cap;
    SglVkPass pass;
};

struct SglVkBlas {
    SglVkObj hdr;
    VkAccelerationStructureKHR accel;
    VkBuffer buffer;
    VkDeviceMemory memory;
    VkDeviceAddress address;
    uint64_t build_scratch_size;
    uint32_t geom_count;
    uint32_t *max_prims;
    uint32_t *max_verts;
    uint32_t *indexed;
    uint32_t flags;
    VkQueryPool compact_query;
    VkFence compact_fence;
    _Atomic uint32_t compact_state; // 0 idle, 1 pending, 2 ready
    uint64_t compacted_size;
};

struct SglVkTlas {
    SglVkObj hdr;
    VkAccelerationStructureKHR accel;
    VkBuffer buffer;
    VkDeviceMemory memory;
    VkBuffer instance_buf;
    VkDeviceMemory instance_mem;
    void *instance_mapped;
    uint32_t max_instances;
    uint32_t flags;
    uint64_t build_scratch_size;
};

static inline uint64_t sgl_vk_fail(SglVkDevice *dev, const char *msg) {
    if (dev) atomic_store(&dev->failed, true);
    fprintf(stderr, "sgl.vulkan: %s\n", msg);
    return 0;
}

// Shared internal helpers
uint32_t sgl_vk_find_memory_type(SglVkDevice *dev, uint32_t type_bits, VkMemoryPropertyFlags req);
VkFormat sgl_vk_format(uint32_t code);
VkImageAspectFlags sgl_vk_format_aspect(uint32_t code);
uint32_t sgl_vk_format_bytes(uint32_t code);
VkCompareOp sgl_vk_compare(uint32_t code);
bool sgl_vk_ensure_scratch(SglVkDevice *dev, uint64_t size);
void sgl_vk_encoder_ref(SglVkEncoder *enc, void *obj);
bool sgl_vk_begin_upload(SglVkQueue *q);
void sgl_vk_queue_reclaim(SglVkQueue *q);
void sgl_vk_queue_flush_uploads(SglVkQueue *q);
void sgl_vk_transition_image(SglVkDevice *dev, VkCommandBuffer cmd, SglVkTexture *tex,
                             VkImageLayout src, VkImageLayout dst);
void sgl_vk_memory_barrier(SglVkDevice *dev, VkCommandBuffer cmd);
uint64_t sgl_vk_rt_limits(SglVkDevice *dev, uint32_t which);
