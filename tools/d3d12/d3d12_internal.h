// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct3D 12 native GPU backend (Windows) for sgl.gpu / sgl.host.
#pragma once

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_6.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <vector>

extern "C" {
#include "../../pkg/gpu/descriptors.h"
#include "../../pkg/gpu/driver.h"
#include "../../pkg/host/gpu_host.h"
}
#include "shader_bridge.h"

enum {
    D3D_MAX_GROUPS = 4,
    D3D_MAX_ENTRIES = 64,
    D3D_MAX_COLORS = 8,
    D3D_MAP_SAMPLERS = 18,
    D3D_SWAP_BUFFERS = 3,
    D3D_CSU_HEAP_CAP = 65536,
    D3D_SMP_HEAP_CAP = 2048,
    D3D_RTV_HEAP_CAP = 1024,
    D3D_DSV_HEAP_CAP = 512,
};

struct SglD3dDevice;
struct SglD3dQueue;
struct SglD3dHost;
struct SglD3dEncoder;
struct SglD3dBuffer;
struct SglD3dTexture;
struct SglD3dView;
struct SglD3dSampler;
struct SglD3dShader;
struct SglD3dLayout;
struct SglD3dGroup;
struct SglD3dRenderPipeline;
struct SglD3dComputePipeline;
struct SglD3dBlas;
struct SglD3dTlas;

struct SglD3dObj {
    virtual ~SglD3dObj() = default;
    std::atomic<uint32_t> refs{1};
    uint32_t kind = 0;
    SglD3dDevice *dev = nullptr;
    void (*destroy)(void *self) = nullptr;
};

static inline void sgl_d3d_obj_init(SglD3dObj *o, uint32_t kind, SglD3dDevice *dev, void (*destroy)(void *)) {
    o->refs.store(1, std::memory_order_relaxed);
    o->kind = kind;
    o->dev = dev;
    o->destroy = destroy;
}

static inline void sgl_d3d_retain(void *p) {
    if (!p) return;
    static_cast<SglD3dObj *>(p)->refs.fetch_add(1, std::memory_order_relaxed);
}

static inline void sgl_d3d_release(void *p) {
    if (!p) return;
    auto *o = static_cast<SglD3dObj *>(p);
    if (o->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
        if (o->destroy) o->destroy(p);
        delete o;
    }
}

template <typename T>
static inline T *d3d_obj(uint64_t h) { return reinterpret_cast<T *>(static_cast<uintptr_t>(h)); }
static inline uint64_t d3d_handle(const void *p) { return static_cast<uint64_t>(reinterpret_cast<uintptr_t>(p)); }

template <typename T>
static inline void com_release(T *&p) {
    if (p) { p->Release(); p = nullptr; }
}

struct SglD3dHeapAlloc {
    ID3D12DescriptorHeap *heap = nullptr;
    D3D12_CPU_DESCRIPTOR_HANDLE cpu_start{};
    D3D12_GPU_DESCRIPTOR_HANDLE gpu_start{};
    UINT stride = 0;
    struct Range { uint32_t base, count; };
    std::vector<Range> available;
    std::mutex lock;

    bool init(ID3D12Device *dev, D3D12_DESCRIPTOR_HEAP_TYPE type, uint32_t cap, bool shader_vis) {
        D3D12_DESCRIPTOR_HEAP_DESC desc{};
        desc.Type = type;
        desc.NumDescriptors = cap;
        desc.Flags = shader_vis ? D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE : D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
        if (FAILED(dev->CreateDescriptorHeap(&desc, IID_PPV_ARGS(&heap)))) return false;
        cpu_start = heap->GetCPUDescriptorHandleForHeapStart();
        if (shader_vis) gpu_start = heap->GetGPUDescriptorHandleForHeapStart();
        stride = dev->GetDescriptorHandleIncrementSize(type);
        // Adjacent free ranges are merged. Even alternating live/free
        // descriptors need at most this many entries, including on release.
        available.reserve((cap + 1) / 2);
        available.push_back({0, cap});
        return true;
    }

    void shutdown() {
        available.clear();
        com_release(heap);
    }

    uint32_t alloc_range(uint32_t count) {
        if (!count) return 0;
        std::lock_guard<std::mutex> g(lock);
        for (auto it = available.begin(); it != available.end(); ++it) {
            if (it->count < count) continue;
            uint32_t base = it->base;
            it->base += count;
            it->count -= count;
            if (!it->count) available.erase(it);
            return base;
        }
        return UINT32_MAX;
    }

    void free_range(uint32_t base, uint32_t count = 1) {
        if (base == UINT32_MAX || !count) return;
        std::lock_guard<std::mutex> g(lock);
        auto next = std::lower_bound(available.begin(), available.end(), base,
            [](const Range &r, uint32_t index) { return r.base < index; });
        if (next != available.begin()) {
            auto prev = next - 1;
            if (prev->base + prev->count == base) {
                prev->count += count;
                if (next != available.end() && base + count == next->base) {
                    prev->count += next->count;
                    available.erase(next);
                }
                return;
            }
        }
        if (next != available.end() && base + count == next->base) {
            next->base = base;
            next->count += count;
        } else {
            available.insert(next, {base, count});
        }
    }

    D3D12_CPU_DESCRIPTOR_HANDLE cpu(uint32_t idx) const {
        D3D12_CPU_DESCRIPTOR_HANDLE h = cpu_start;
        h.ptr += static_cast<SIZE_T>(idx) * stride;
        return h;
    }

    D3D12_GPU_DESCRIPTOR_HANDLE gpu(uint32_t idx) const {
        D3D12_GPU_DESCRIPTOR_HANDLE h = gpu_start;
        h.ptr += static_cast<UINT64>(idx) * stride;
        return h;
    }
};

struct SglD3dRetired {
    uint64_t fence_value = 0;
    ID3D12CommandAllocator *alloc = nullptr;
    ID3D12GraphicsCommandList4 *list = nullptr;
    std::vector<SglD3dObj *> refs;
    bool tracked = false;
};

struct SglD3dUploadPage {
    ID3D12Resource *res = nullptr;
    uint8_t *mapped = nullptr;
    uint64_t capacity = 0;
    uint64_t used = 0;
    uint64_t owner_fence = 0;
};

struct SglD3dDevice {
    IDXGIFactory6 *factory = nullptr;
    IDXGIAdapter1 *adapter = nullptr;
    ID3D12Device5 *device = nullptr;
    ID3D12InfoQueue1 *info_queue = nullptr;
    DWORD validation_cookie = 0;
    SglD3dQueue *queue = nullptr;
    SglD3dHeapAlloc csu_heap;
    SglD3dHeapAlloc smp_heap;
    SglD3dHeapAlloc rtv_heap;
    SglD3dHeapAlloc dsv_heap;
    D3D12_CPU_DESCRIPTOR_HANDLE null_rtv{};
    ID3D12CommandSignature *draw_sig = nullptr;
    ID3D12CommandSignature *draw_indexed_sig = nullptr;
    ID3D12CommandSignature *dispatch_sig = nullptr;
    SglD3dBuffer *zero_upload = nullptr;
    ID3D12Resource *accel_scratch = nullptr;
    uint64_t accel_scratch_size = 0;
    std::atomic<bool> failed{false};
    // Capabilities
    bool has_timestamps = false;
    float timestamp_period = 0.0f;
    bool has_f16 = false;
    bool has_subgroups = false;
    bool has_hw_rt = false;
    bool has_ray_maps = false;
    bool has_rg11b10_render = true;
    uint32_t ray_maps_slots = 0;
};

struct SglD3dQueue {
    SglD3dDevice *dev = nullptr;
    ID3D12CommandQueue *queue = nullptr;
    ID3D12Fence *fence = nullptr;
    HANDLE fence_event = nullptr;
    std::atomic<uint64_t> next_fence{1};
    uint64_t last_submitted = 0;
    bool signal_pending = false;
    std::atomic<uint32_t> in_flight{0};
    // Deferred upload list
    ID3D12CommandAllocator *upload_alloc = nullptr;
    ID3D12GraphicsCommandList4 *upload_list = nullptr;
    std::vector<SglD3dObj *> upload_refs;
    std::vector<SglD3dUploadPage *> pages;
    SglD3dUploadPage *current_page = nullptr;
    std::vector<SglD3dRetired *> retired;
    std::mutex lock;
};

struct SglD3dTimingSlot {
    ID3D12QueryHeap *heap = nullptr;
    ID3D12Resource *readback = nullptr;
    uint64_t submitted_fence = 0;
    uint32_t count = 0;
};

struct SglD3dSwapImage {
    SglD3dTexture *tex = nullptr;
    SglD3dView *view = nullptr;
};

struct SglD3dHost {
    SglD3dDevice *dev = nullptr;
    SglD3dQueue *queue = nullptr;
    SglD3dTimingSlot ring[SGL_HOST_TIMING_SLOTS];
    uint32_t timing_first = 0, timing_busy = 0, timing_capacity = 0;
    HWND hwnd = nullptr;
    IDXGISwapChain3 *swapchain = nullptr;
    SglD3dSwapImage swap_images[D3D_SWAP_BUFFERS];
    uint32_t swap_w = 0, swap_h = 0, swap_fmt = 3;
    uint32_t swap_index = 0;
    bool surface_configured = false;
    bool frame_active = false;
    uint64_t frame_encoder = 0;
};

// The queue owns committed state. An encoder links only the subresources it
// touched, held alive by its existing resource, view and group references.
struct SglD3dState {
    D3D12_RESOURCE_STATES committed = D3D12_RESOURCE_STATE_COMMON;
    D3D12_RESOURCE_STATES pending = D3D12_RESOURCE_STATE_COMMON;
    SglD3dEncoder *owner = nullptr;
    SglD3dState *next = nullptr;
};

struct SglD3dResource : SglD3dObj {
    ID3D12Resource *res = nullptr;
    SglD3dState first;
    std::vector<SglD3dState> extra;

    SglD3dState &state(uint32_t index) { return index ? extra[index - 1] : first; }
    void barrier(ID3D12GraphicsCommandList *list, uint32_t index,
                 D3D12_RESOURCE_STATES before, D3D12_RESOURCE_STATES after);
    void begin_upload(ID3D12GraphicsCommandList *list, uint32_t index = 0);
    void finish_upload(ID3D12GraphicsCommandList *list, uint32_t index = 0);
};

struct SglD3dBuffer : SglD3dResource {
    uint64_t size = 0;
    uint32_t usage = 0;
    void *mapped = nullptr;
    D3D12_GPU_VIRTUAL_ADDRESS gpu_addr = 0;
};

struct SglD3dTexture : SglD3dResource {
    uint32_t width = 0, height = 0, depth = 1, layers = 1, mips = 1, format = 0, samples = 1, usage = 0;
    DXGI_FORMAT dxgi_format = DXGI_FORMAT_UNKNOWN;
    DXGI_FORMAT rtv_format = DXGI_FORMAT_UNKNOWN;
    DXGI_FORMAT srv_format = DXGI_FORMAT_UNKNOWN;
    bool is_3d = false;
    bool is_depth = false;
    bool owned = true;

    bool has_stencil() const { return format == 22 || format == 23; }
    bool contains(uint32_t mip, uint32_t layer, uint32_t count) const {
        if (mip >= mips) return false;
        uint32_t extent = is_3d ? std::max(1u, depth >> mip) : layers;
        return layer < extent && count <= extent - layer;
    }
    // All Z slices in a volume mip share one subresource.
    uint32_t index(uint32_t mip, uint32_t layer, uint32_t plane = 0) const {
        return mip + mips * ((is_3d ? 0 : layer) + layers * plane);
    }
};

struct SglD3dView : SglD3dObj {
    SglD3dTexture *texture = nullptr;
    uint32_t dim = 1, base_layer = 0, layers = 1, base_mip = 0, mips = 1, format = 0, aspect = 0;
    DXGI_FORMAT dxgi_format = DXGI_FORMAT_UNKNOWN;
    uint32_t rtv_idx = UINT32_MAX;
    uint32_t dsv_idx[4] = {UINT32_MAX, UINT32_MAX, UINT32_MAX, UINT32_MAX};

    uint32_t sampled_plane() const {
        return texture->format == 22 || (texture->format == 23 && aspect == 2) ? 1 : 0;
    }
};

struct SglD3dSampler : SglD3dObj {
    D3D12_SAMPLER_DESC desc{};
    uint32_t heap_idx = UINT32_MAX;
    bool is_comparison = false;
};

enum SglD3dLang { SGL_D3D_WGSL = 0, SGL_D3D_HLSL = 1, SGL_D3D_DXIL = 2, SGL_D3D_SLANG = 3 };

struct SglD3dShader : SglD3dObj {
    uint8_t *source = nullptr;
    size_t length = 0;
    SglD3dLang language = SGL_D3D_WGSL;
};

struct SglD3dEntry {
    uint32_t binding = 0;
    uint32_t format = 0;
    uint32_t array_count = 1;
    uint8_t visibility = 0;
    uint8_t kind = 0;
    bool is_dynamic = false;
    bool is_sampler = false;
    bool is_uav = false;
    bool is_cbv = false;
};

struct SglD3dLayout : SglD3dObj {
    uint32_t count = 0;
    uint32_t dynamics = 0;
    bool is_ray_maps = false;
    SglD3dEntry entries[D3D_MAX_ENTRIES];
};

struct SglD3dGroup : SglD3dObj {
    ~SglD3dGroup() override;
    SglD3dLayout *layout = nullptr;
    // Direct descriptor tables (for Slang HLSL: b#/t#/u#/s# in space<g>)
    uint32_t csu_base = UINT32_MAX;
    uint32_t csu_count = 0;
    uint32_t smp_base = UINT32_MAX;
    uint32_t smp_count = 0;
    // Dynamic uniform buffers stored directly by GPU virtual address
    D3D12_GPU_VIRTUAL_ADDRESS dyn_addrs[D3D_MAX_ENTRIES]{};
    uint32_t dyn_count = 0;
    // Per-group sampler index buffer for Naga-translated WGSL (t<g>, space253)
    ID3D12Resource *smp_idx_buf = nullptr;
    uint32_t smp_idx_srv = UINT32_MAX;
    bool create_sampler_indices(const uint32_t *indices, uint32_t count);
    std::vector<SglD3dObj *> refs;
    struct ViewBinding { SglD3dView *view; D3D12_RESOURCE_STATES state; };
    std::vector<ViewBinding> views;
    std::vector<SglD3dBuffer *> buffers;
    std::vector<D3D12_RESOURCE_STATES> buf_states;
};

struct SglD3dRootBinding {
    uint8_t group = 0;
    uint8_t kind = 0; // 1 = csu table, 2 = smp table, 3 = dyn root CBV, 4 = naga smp idx SRV, 5 = naga smp heap
    uint8_t dyn_index = 0;
    uint8_t root_param = 0;
};

struct SglD3dRenderPipeline : SglD3dObj {
    ID3D12RootSignature *root_sig = nullptr;
    ID3D12PipelineState *pso = nullptr;
    D3D12_PRIMITIVE_TOPOLOGY topology = D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    uint32_t strides[MAX_SLOTS]{};
    std::vector<SglD3dRootBinding> root_map;
};

struct SglD3dComputePipeline : SglD3dObj {
    ID3D12RootSignature *root_sig = nullptr;
    ID3D12PipelineState *pso = nullptr;
    std::vector<SglD3dRootBinding> root_map;
};

struct SglD3dPass {
    SglD3dEncoder *enc = nullptr;
    bool is_compute = false;
    bool active = false;
    uint32_t width = 0, height = 0;
    SglD3dRenderPipeline *rpipe = nullptr;
    SglD3dComputePipeline *cpipe = nullptr;
    SglD3dGroup *groups[D3D_MAX_GROUPS]{};
    uint32_t dyn_offsets[D3D_MAX_GROUPS][D3D_MAX_ENTRIES]{};
    uint32_t dyn_counts[D3D_MAX_GROUPS]{};
    uint8_t dirty_groups = 0;
    SglD3dView *resolve_src[D3D_MAX_COLORS]{};
    SglD3dView *resolve_dst[D3D_MAX_COLORS]{};
    uint32_t resolve_count = 0;
    SglD3dTimingSlot *timing = nullptr;
    uint32_t timing_end = UINT32_MAX;
};

struct SglD3dEncoder {
    SglD3dDevice *dev = nullptr;
    SglD3dQueue *queue = nullptr;
    ID3D12CommandAllocator *alloc = nullptr;
    ID3D12GraphicsCommandList4 *list = nullptr;
    std::vector<SglD3dObj *> refs;
    SglD3dState *resources = nullptr;
    SglD3dPass pass;
};

struct SglD3dBlas : SglD3dObj {
    ID3D12Resource *res = nullptr;
    D3D12_GPU_VIRTUAL_ADDRESS gpu_addr = 0;
    uint64_t scratch_size = 0;
    uint32_t flags = 0;
    ID3D12Resource *compact_info_buf = nullptr;
    std::atomic<uint32_t> compact_state{0};
    uint64_t compacted_size = 0;
};

struct SglD3dTlas : SglD3dObj {
    ID3D12Resource *res = nullptr;
    D3D12_GPU_VIRTUAL_ADDRESS gpu_addr = 0;
    ID3D12Resource *inst_buf = nullptr;
    void *inst_mapped = nullptr;
    uint32_t max_instances = 0;
    uint32_t flags = 0;
    uint64_t scratch_size = 0;
};

static inline uint64_t sgl_d3d_fail(SglD3dDevice *dev, const char *msg) {
    if (dev) dev->failed.store(true, std::memory_order_release);
    fprintf(stderr, "sgl.d3d12: %s\n", msg);
    return 0;
}

DXGI_FORMAT sgl_d3d_format(uint32_t code);
DXGI_FORMAT sgl_d3d_typeless_format(uint32_t code);
DXGI_FORMAT sgl_d3d_srv_format(uint32_t code, uint32_t aspect);
uint32_t sgl_d3d_format_bytes(uint32_t code);
D3D12_COMPARISON_FUNC sgl_d3d_compare(uint32_t code);
void sgl_d3d_encoder_ref(SglD3dEncoder *enc, void *obj);
void sgl_d3d_transition(SglD3dEncoder *enc, SglD3dResource *resource, D3D12_RESOURCE_STATES dst, uint32_t index);
void sgl_d3d_transition(SglD3dEncoder *enc, SglD3dBuffer *buf, D3D12_RESOURCE_STATES dst);
void sgl_d3d_uav_barrier(ID3D12GraphicsCommandList *list);
void sgl_d3d_queue_reclaim(SglD3dQueue *q);
void sgl_d3d_queue_flush_uploads(SglD3dQueue *q);
bool sgl_d3d_ensure_scratch(SglD3dDevice *dev, uint64_t size);
uint64_t sgl_d3d_rt_limits(SglD3dDevice *dev, uint32_t which);
uint32_t sgl_d3d_view_rtv(SglD3dView *v);
uint32_t sgl_d3d_view_dsv(SglD3dView *v, D3D12_DSV_FLAGS flags);
void sgl_d3d_create_view_srv(SglD3dDevice *dev, SglD3dView *v, D3D12_CPU_DESCRIPTOR_HANDLE dst);
void sgl_d3d_create_view_uav(SglD3dDevice *dev, SglD3dView *v, D3D12_CPU_DESCRIPTOR_HANDLE dst);
