// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct3D 12 host lifecycle, queue, fence tracking, timestamps, and DXGI HWND swapchain.
#include "d3d12_internal.h"

// Blood invokes the linker directly. Carry the backend's
// Windows dependencies in the host object for MSVC builds.
#ifdef _MSC_VER
#pragma comment(lib, "d3d12.lib")
#pragma comment(lib, "dxgi.lib")
#pragma comment(lib, "ole32.lib")
#endif

static bool create_command_signatures(SglD3dDevice *d) {
    D3D12_INDIRECT_ARGUMENT_DESC arg{};
    D3D12_COMMAND_SIGNATURE_DESC desc{};
    desc.NumArgumentDescs = 1;
    desc.pArgumentDescs = &arg;

    arg.Type = D3D12_INDIRECT_ARGUMENT_TYPE_DRAW;
    desc.ByteStride = 16;
    if (FAILED(d->device->CreateCommandSignature(&desc, nullptr, IID_PPV_ARGS(&d->draw_sig)))) return false;

    arg.Type = D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED;
    desc.ByteStride = 20;
    if (FAILED(d->device->CreateCommandSignature(&desc, nullptr, IID_PPV_ARGS(&d->draw_indexed_sig)))) return false;

    arg.Type = D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH;
    desc.ByteStride = 12;
    if (FAILED(d->device->CreateCommandSignature(&desc, nullptr, IID_PPV_ARGS(&d->dispatch_sig)))) return false;
    return true;
}

static bool env_enabled(const char *name) {
    const char *value = std::getenv(name);
    return value && !std::strcmp(value, "1");
}

static bool enable_debug_layer() {
    ID3D12Debug *dbg = nullptr;
    HRESULT hr = D3D12GetDebugInterface(IID_PPV_ARGS(&dbg));
    if (FAILED(hr)) {
        fprintf(stderr, "sgl.d3d12: SGL_D3D12_VALIDATION=1 requires the D3D12 debug layer "
                        "(0x%08lx). Install the Windows Graphics Tools optional feature.\n", hr);
        return false;
    }
    dbg->EnableDebugLayer();
    dbg->Release();
    return true;
}

static void CALLBACK validation_message(D3D12_MESSAGE_CATEGORY, D3D12_MESSAGE_SEVERITY severity,
                                        D3D12_MESSAGE_ID id, LPCSTR description, void *context) {
    if (severity != D3D12_MESSAGE_SEVERITY_ERROR && severity != D3D12_MESSAGE_SEVERITY_CORRUPTION) return;
    // The runtime can call from another thread. Never call D3D from here.
    static_cast<SglD3dDevice *>(context)->failed.store(true, std::memory_order_release);
    fprintf(stderr, "sgl.d3d12 validation error %d: %s\n", static_cast<int>(id), description);
}

static SglD3dHost *create_host(HWND hwnd) {
    const bool validation = env_enabled("SGL_D3D12_VALIDATION");
    const bool force_warp = env_enabled("SGL_D3D12_WARP");
    if (validation) {
        // Enabling the layer again after device creation removes existing devices.
        static const bool enabled = enable_debug_layer();
        if (!enabled) return nullptr;
    }

    auto *host = new SglD3dHost();
    auto *dev = new SglD3dDevice();
    auto *q = new SglD3dQueue();
    host->dev = dev;
    host->queue = q;
    host->hwnd = hwnd;
    dev->queue = q;
    q->dev = dev;

    HRESULT hr = CreateDXGIFactory2(validation ? DXGI_CREATE_FACTORY_DEBUG : 0, IID_PPV_ARGS(&dev->factory));
    if (FAILED(hr)) {
        fprintf(stderr, "sgl.d3d12: CreateDXGIFactory2 failed (0x%08lx)\n", hr);
        goto fail;
    }

    // Prefer high-performance hardware unless the caller explicitly requested WARP.
    if (!force_warp) {
        for (UINT i = 0;; ++i) {
            IDXGIAdapter1 *cand = nullptr;
            if (FAILED(dev->factory->EnumAdapterByGpuPreference(i, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE,
                                                                IID_PPV_ARGS(&cand))))
                break;
            DXGI_ADAPTER_DESC1 desc{};
            cand->GetDesc1(&desc);
            if ((desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) == 0 &&
                SUCCEEDED(D3D12CreateDevice(cand, D3D_FEATURE_LEVEL_12_0, IID_PPV_ARGS(&dev->device)))) {
                dev->adapter = cand;
                break;
            }
            cand->Release();
        }
    }
    if (!dev->device) {
        hr = dev->factory->EnumWarpAdapter(IID_PPV_ARGS(&dev->adapter));
        if (FAILED(hr)) {
            fprintf(stderr, "sgl.d3d12: EnumWarpAdapter failed (0x%08lx)\n", hr);
            goto fail;
        }
        hr = D3D12CreateDevice(dev->adapter, D3D_FEATURE_LEVEL_12_0, IID_PPV_ARGS(&dev->device));
        if (FAILED(hr)) {
            fprintf(stderr, "sgl.d3d12: D3D12CreateDevice on WARP failed (0x%08lx)\n", hr);
            goto fail;
        }
        if (force_warp) fprintf(stderr, "sgl.d3d12: using WARP (SGL_D3D12_WARP=1)\n");
    }
    if (validation) {
        hr = dev->device->QueryInterface(IID_PPV_ARGS(&dev->info_queue));
        if (FAILED(hr)) {
            fprintf(stderr, "sgl.d3d12: validation requires ID3D12InfoQueue1 (0x%08lx)\n", hr);
            goto fail;
        }
        hr = dev->info_queue->RegisterMessageCallback(validation_message, D3D12_MESSAGE_CALLBACK_FLAG_NONE,
                                                       dev, &dev->validation_cookie);
        if (FAILED(hr)) {
            fprintf(stderr, "sgl.d3d12: RegisterMessageCallback failed (0x%08lx)\n", hr);
            com_release(dev->info_queue);
            goto fail;
        }
        fprintf(stderr, "sgl.d3d12: debug layer validation enabled\n");
    }

    // Probe capabilities
    {
        D3D12_FEATURE_DATA_D3D12_OPTIONS opts{};
        if (SUCCEEDED(dev->device->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS, &opts, sizeof(opts)))) {
            dev->has_ray_maps = opts.ResourceBindingTier >= D3D12_RESOURCE_BINDING_TIER_2;
            if (dev->has_ray_maps) dev->ray_maps_slots = (4096 - D3D_MAP_SAMPLERS) / 2;
        }
        D3D12_FEATURE_DATA_D3D12_OPTIONS1 opts1{};
        if (SUCCEEDED(dev->device->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS1, &opts1, sizeof(opts1)))) {
            dev->has_subgroups = opts1.WaveOps != FALSE && opts1.WaveLaneCountMin >= 4;
        }
        D3D12_FEATURE_DATA_D3D12_OPTIONS4 opts4{};
        if (SUCCEEDED(dev->device->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS4, &opts4, sizeof(opts4)))) {
            dev->has_f16 = opts4.Native16BitShaderOpsSupported != FALSE;
        }
        D3D12_FEATURE_DATA_D3D12_OPTIONS5 opts5{};
        if (!env_enabled("SGL_DISABLE_HW_RT") &&
            SUCCEEDED(dev->device->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5, &opts5, sizeof(opts5)))) {
            dev->has_hw_rt = opts5.RaytracingTier >= D3D12_RAYTRACING_TIER_1_1;
        }
    }

    if (!dev->csu_heap.init(dev->device, D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, D3D_CSU_HEAP_CAP, true) ||
        !dev->smp_heap.init(dev->device, D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER, D3D_SMP_HEAP_CAP, true) ||
        !dev->rtv_heap.init(dev->device, D3D12_DESCRIPTOR_HEAP_TYPE_RTV, D3D_RTV_HEAP_CAP + 1, false) ||
        !dev->dsv_heap.init(dev->device, D3D12_DESCRIPTOR_HEAP_TYPE_DSV, D3D_DSV_HEAP_CAP, false) ||
        !create_command_signatures(dev))
        goto fail;

    {
        // Empty MRT slots need a real descriptor for the lifetime of the RTV heap.
        uint32_t slot = dev->rtv_heap.alloc_range(1);
        if (slot == UINT32_MAX) goto fail;
        dev->null_rtv = dev->rtv_heap.cpu(slot);
        D3D12_RENDER_TARGET_VIEW_DESC desc{};
        desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
        desc.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D;
        dev->device->CreateRenderTargetView(nullptr, &desc, dev->null_rtv);
    }

    {
        D3D12_COMMAND_QUEUE_DESC qd{};
        qd.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
        if (FAILED(dev->device->CreateCommandQueue(&qd, IID_PPV_ARGS(&q->queue)))) goto fail;
        if (FAILED(dev->device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&q->fence)))) goto fail;
        q->fence_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!q->fence_event) goto fail;

        UINT64 freq = 0;
        if (SUCCEEDED(q->queue->GetTimestampFrequency(&freq)) && freq > 0) {
            dev->has_timestamps = true;
            dev->timestamp_period = static_cast<float>(1e9 / static_cast<double>(freq));
        }
    }
    return host;

fail:
    sgl_host_gpu_close(d3d_handle(host));
    return nullptr;
}

extern "C" uint64_t sgl_host_gpu_open_headless(void) { return d3d_handle(create_host(nullptr)); }
extern "C" uint64_t sgl_host_gpu_open_metal_layer(void *l) { (void)l; return 0; }
extern "C" uint64_t sgl_host_gpu_open_xlib(void *d, uint64_t w) { (void)d; (void)w; return 0; }
extern "C" uint64_t sgl_host_gpu_open_wayland(void *d, void *s) { (void)d; (void)s; return 0; }
extern "C" uint64_t sgl_host_gpu_open_win32(void *hinst, void *hwnd) {
    (void)hinst;
    return d3d_handle(create_host(static_cast<HWND>(hwnd)));
}

static bool drain_queue(SglD3dQueue *q, uint64_t value) {
    if (q->fence->GetCompletedValue() >= value) return true;
    if (q->signal_pending) {
        // A later marker also covers the previously submitted, unfenced list.
        uint64_t marker = q->next_fence.fetch_add(1, std::memory_order_acq_rel);
        if (FAILED(q->queue->Signal(q->fence, marker))) {
            sgl_d3d_fail(q->dev, "cannot fence submitted GPU work");
            return q->fence->GetCompletedValue() >= value;
        }
        q->signal_pending = false;
    }
    // A null event makes this a synchronous wait. If event registration
    // runs out of memory, poll the successfully queued fence instead.
    if (FAILED(q->fence->SetEventOnCompletion(value, nullptr))) {
        while (q->fence->GetCompletedValue() < value) Sleep(1);
    }
    return true;
}

void sgl_d3d_queue_reclaim(SglD3dQueue *q) {
    if (!q || !q->fence) return;
    uint64_t done = q->fence->GetCompletedValue();
    if (done == UINT64_MAX) q->dev->failed.store(true, std::memory_order_release);
    size_t keep = 0;
    for (size_t i = 0; i < q->retired.size(); ++i) {
        SglD3dRetired *r = q->retired[i];
        if (r->fence_value <= done) {
            if (r->tracked) q->in_flight.fetch_sub(1, std::memory_order_acq_rel);
            for (SglD3dObj *o : r->refs) sgl_d3d_release(o);
            com_release(r->list);
            com_release(r->alloc);
            delete r;
        } else {
            q->retired[keep++] = r;
        }
    }
    q->retired.resize(keep);
}

static void settle_resources(SglD3dEncoder *enc, bool submitted) {
    while (enc->resources) {
        auto *r = enc->resources;
        enc->resources = r->next;
        if (submitted) r->committed = r->pending;
        r->owner = nullptr;
        r->next = nullptr;
    }
}

static uint64_t submit_list(SglD3dQueue *q, ID3D12CommandAllocator *alloc, ID3D12GraphicsCommandList4 *list,
                            std::vector<SglD3dObj *> &&refs, bool tracked, SglD3dEncoder *enc = nullptr) {
    if (list) {
        if (FAILED(list->Close())) {
            if (enc) settle_resources(enc, false);
            com_release(list);
            com_release(alloc);
            for (SglD3dObj *o : refs) sgl_d3d_release(o);
            sgl_d3d_fail(q->dev, "ID3D12GraphicsCommandList::Close failed");
            return 0;
        }
        ID3D12CommandList *lists[] = {list};
        q->queue->ExecuteCommandLists(1, lists);
        if (enc) settle_resources(enc, true);
    }
    uint64_t val = q->next_fence.fetch_add(1, std::memory_order_acq_rel);
    bool signaled = SUCCEEDED(q->queue->Signal(q->fence, val));
    if (!signaled) {
        sgl_d3d_fail(q->dev, "ID3D12CommandQueue::Signal failed");
        if (!list) return 0;
        // ExecuteCommandLists already took ownership of the work. Keep its
        // references and upload pages retired under this value until covered.
    }
    if (tracked) q->in_flight.fetch_add(1, std::memory_order_acq_rel);
    q->signal_pending = !signaled;
    q->last_submitted = val;
    auto *r = new SglD3dRetired();
    r->fence_value = val;
    r->alloc = alloc;
    r->list = list;
    r->refs = std::move(refs);
    r->tracked = tracked;
    q->retired.push_back(r);
    return val;
}

void sgl_d3d_queue_flush_uploads(SglD3dQueue *q) {
    if (!q || !q->upload_list) return;
    ID3D12CommandAllocator *alloc = q->upload_alloc;
    ID3D12GraphicsCommandList4 *list = q->upload_list;
    std::vector<SglD3dObj *> refs = std::move(q->upload_refs);
    q->upload_alloc = nullptr;
    q->upload_list = nullptr;
    q->upload_refs.clear();
    uint64_t fv = submit_list(q, alloc, list, std::move(refs), false);
    for (SglD3dUploadPage *p : q->pages) {
        if (p->owner_fence == UINT64_MAX) p->owner_fence = fv;
    }
    q->current_page = nullptr;
}

static void destroy_swap_images(SglD3dHost *host) {
    for (int i = 0; i < D3D_SWAP_BUFFERS; ++i) {
        if (host->swap_images[i].view) {
            sgl_d3d_release(host->swap_images[i].view);
            host->swap_images[i].view = nullptr;
        }
        if (host->swap_images[i].tex) {
            sgl_d3d_release(host->swap_images[i].tex);
            host->swap_images[i].tex = nullptr;
        }
    }
    host->surface_configured = false;
}

extern "C" void sgl_host_gpu_close(uint64_t h) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host) return;
    SglD3dDevice *dev = host->dev;
    SglD3dQueue *q = host->queue;
    if (host->frame_active) sgl_host_surface_end_frame(h, 0, nullptr, nullptr, nullptr);
    if (q && q->fence) {
        sgl_d3d_queue_flush_uploads(q);
        if (!drain_queue(q, q->last_submitted)) {
            // A live device rejected both signals. We cannot safely release
            // any GPU dependencies, or wait on a marker that was never queued.
            if (dev->info_queue) dev->info_queue->UnregisterMessageCallback(dev->validation_cookie);
            return;
        }
        sgl_d3d_queue_reclaim(q);
    }
    for (int i = 0; i < SGL_HOST_TIMING_SLOTS; ++i) {
        com_release(host->ring[i].heap);
        com_release(host->ring[i].readback);
    }
    destroy_swap_images(host);
    com_release(host->swapchain);
    if (q) {
        for (SglD3dUploadPage *p : q->pages) {
            if (p->res && p->mapped) p->res->Unmap(0, nullptr);
            com_release(p->res);
            delete p;
        }
        q->pages.clear();
        for (SglD3dObj *o : q->upload_refs) sgl_d3d_release(o);
        com_release(q->upload_list);
        com_release(q->upload_alloc);
        if (q->fence_event) CloseHandle(q->fence_event);
        com_release(q->fence);
        com_release(q->queue);
        delete q;
    }
    if (dev) {
        sgl_d3d_release(dev->zero_upload);
        sgl_d3d_release(dev->indirect_scratch);
        com_release(dev->accel_scratch);
        com_release(dev->draw_sig);
        com_release(dev->draw_indexed_sig);
        com_release(dev->dispatch_sig);
        dev->csu_heap.shutdown();
        dev->smp_heap.shutdown();
        dev->rtv_heap.shutdown();
        dev->dsv_heap.shutdown();
        if (dev->info_queue) {
            dev->info_queue->UnregisterMessageCallback(dev->validation_cookie);
            com_release(dev->info_queue);
        }
        com_release(dev->device);
        com_release(dev->adapter);
        com_release(dev->factory);
        delete dev;
    }
    delete host;
}

extern "C" uint64_t sgl_host_gpu_device(uint64_t h) { return h ? d3d_handle(d3d_obj<SglD3dHost>(h)->dev) : 0; }
extern "C" uint64_t sgl_host_gpu_queue(uint64_t h) { return h ? d3d_handle(d3d_obj<SglD3dHost>(h)->queue) : 0; }
extern "C" int32_t sgl_host_gpu_error(uint64_t h) { return !h || d3d_obj<SglD3dHost>(h)->dev->failed.load(std::memory_order_acquire); }
extern "C" void sgl_host_gpu_clear_error(uint64_t h) { if (h) d3d_obj<SglD3dHost>(h)->dev->failed.store(false, std::memory_order_release); }
extern "C" int32_t sgl_host_gpu_has_timestamps(uint64_t h) { return h && d3d_obj<SglD3dHost>(h)->dev->has_timestamps; }
extern "C" float sgl_host_gpu_timestamp_period(uint64_t h) { return h ? d3d_obj<SglD3dHost>(h)->dev->timestamp_period : 0.0f; }
extern "C" uint32_t sgl_host_gpu_max_texture_2d(uint64_t h) { return static_cast<uint32_t>(sgl_limit(sgl_host_gpu_device(h), 0)); }
extern "C" void sgl_host_capture_start(uint64_t h) { (void)h; }
extern "C" void sgl_host_capture_stop(uint64_t h) { (void)h; }

extern "C" uint64_t sgl_host_now_ns(void) {
    LARGE_INTEGER freq{}, now{};
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&now);
    return sgl_qpc_ns(static_cast<uint64_t>(now.QuadPart), static_cast<uint64_t>(freq.QuadPart));
}

extern "C" void sgl_host_gpu_poll(uint64_t h, int32_t wait) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host) return;
    if (wait) {
        sgl_d3d_queue_flush_uploads(host->queue);
        drain_queue(host->queue, host->queue->last_submitted);
    }
    sgl_d3d_queue_reclaim(host->queue);
}

extern "C" uint64_t sgl_host_encoder_new(uint64_t h) {
    if (sgl_host_gpu_error(h)) return 0;
    auto *host = d3d_obj<SglD3dHost>(h);
    auto *enc = new SglD3dEncoder();
    enc->dev = host->dev;
    enc->queue = host->queue;
    if (FAILED(host->dev->device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&enc->alloc))) ||
        FAILED(host->dev->device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, enc->alloc, nullptr,
                                                    IID_PPV_ARGS(&enc->list)))) {
        com_release(enc->list);
        com_release(enc->alloc);
        delete enc;
        return sgl_d3d_fail(host->dev, "command list creation failed");
    }
    ID3D12DescriptorHeap *heaps[] = {host->dev->csu_heap.heap, host->dev->smp_heap.heap};
    enc->list->SetDescriptorHeaps(2, heaps);
    return d3d_handle(enc);
}

extern "C" void sgl_host_encoder_drop(uint64_t e) {
    auto *enc = d3d_obj<SglD3dEncoder>(e);
    if (!enc) return;
    if (enc->list) enc->list->Close();
    com_release(enc->list);
    com_release(enc->alloc);
    settle_resources(enc, false);
    for (SglD3dObj *o : enc->refs) sgl_d3d_release(o);
    delete enc;
}

static int32_t submit_encoder(uint64_t h, uint64_t e, bool tracked) {
    auto *host = d3d_obj<SglD3dHost>(h);
    auto *enc = d3d_obj<SglD3dEncoder>(e);
    if (!enc) return 0;
    if (!host || sgl_host_gpu_error(h)) {
        sgl_host_encoder_drop(e);
        return 0;
    }
    sgl_d3d_queue_flush_uploads(host->queue);
    if (sgl_host_gpu_error(h)) {
        sgl_host_encoder_drop(e);
        return 0;
    }
    uint64_t fv = submit_list(host->queue, enc->alloc, enc->list, std::move(enc->refs), tracked, enc);
    delete enc;
    if (!fv) return 0;
    sgl_d3d_queue_reclaim(host->queue);
    return 1;
}

extern "C" int32_t sgl_host_encoder_submit(uint64_t h, uint64_t e) { return submit_encoder(h, e, false); }
extern "C" int32_t sgl_host_encoder_submit_tracked(uint64_t h, uint64_t e) { return submit_encoder(h, e, true); }

extern "C" uint32_t sgl_host_queue_track(uint64_t h) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host || sgl_host_gpu_error(h)) return 0;
    sgl_d3d_queue_flush_uploads(host->queue);
    if (sgl_host_gpu_error(h)) return 0;
    if (!submit_list(host->queue, nullptr, nullptr, {}, true)) return 0;
    return host->queue->in_flight.load(std::memory_order_acquire);
}

extern "C" uint32_t sgl_host_queue_in_flight(uint64_t h) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host) return 0;
    sgl_d3d_queue_reclaim(host->queue);
    return host->queue->in_flight.load(std::memory_order_acquire);
}

extern "C" int32_t sgl_host_read_buffer(uint64_t h, uint64_t buf_h, uint64_t size, uint8_t *dst, size_t len) {
    auto *host = d3d_obj<SglD3dHost>(h);
    auto *src = d3d_obj<SglD3dBuffer>(buf_h);
    if (!host || !src || !dst || !size || size > len || size > src->size) return 0;
    if (src->mapped && (src->usage & 1u)) {
        sgl_host_gpu_poll(h, 1);
        if (sgl_host_gpu_error(h)) return 0;
        std::memcpy(dst, src->mapped, static_cast<size_t>(size));
        return 1;
    }
    uint64_t staging = sgl_buffer(d3d_handle(host->dev), size, 1 | 8);
    if (!staging) return 0;
    uint64_t enc = sgl_host_encoder_new(h);
    if (!enc) { sgl_release(1, staging); return 0; }
    sgl_copy_buffer(enc, buf_h, 0, staging, 0, size);
    int32_t ok = sgl_host_encoder_submit(h, enc);
    if (ok) {
        sgl_host_gpu_poll(h, 1);
        ok = !sgl_host_gpu_error(h);
        if (ok) std::memcpy(dst, d3d_obj<SglD3dBuffer>(staging)->mapped, static_cast<size_t>(size));
    }
    sgl_release(1, staging);
    return ok;
}

// 4-slot async timestamp ring
extern "C" int32_t sgl_host_timing_init(uint64_t h, uint32_t cap) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host || !cap || !host->dev->has_timestamps) return 0;
    // Command lists borrow the ring's heap and readback until the queue drains.
    if (host->timing_capacity) sgl_host_gpu_poll(h, 1);
    if (sgl_host_gpu_error(h)) return 0;
    host->timing_first = host->timing_busy = host->timing_capacity = 0;
    for (int i = 0; i < SGL_HOST_TIMING_SLOTS; ++i) {
        com_release(host->ring[i].heap);
        com_release(host->ring[i].readback);
        host->ring[i] = {};
        D3D12_QUERY_HEAP_DESC qd{};
        qd.Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP;
        qd.Count = cap;
        if (FAILED(host->dev->device->CreateQueryHeap(&qd, IID_PPV_ARGS(&host->ring[i].heap))))
            return static_cast<int32_t>(sgl_d3d_fail(host->dev, "timestamp query heap failed"));
        D3D12_HEAP_PROPERTIES hp{};
        hp.Type = D3D12_HEAP_TYPE_READBACK;
        D3D12_RESOURCE_DESC rd{};
        rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
        rd.Width = static_cast<UINT64>(cap) * sizeof(uint64_t);
        rd.Height = 1;
        rd.DepthOrArraySize = 1;
        rd.MipLevels = 1;
        rd.SampleDesc.Count = 1;
        rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        if (FAILED(host->dev->device->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
                                                              D3D12_RESOURCE_STATE_COPY_DEST, nullptr,
                                                              IID_PPV_ARGS(&host->ring[i].readback))))
            return static_cast<int32_t>(sgl_d3d_fail(host->dev, "timestamp readback failed"));
    }
    host->timing_capacity = cap;
    return 1;
}

extern "C" int32_t sgl_host_timing_poll(uint64_t h) {
    sgl_host_gpu_poll(h, 0);
    return !sgl_host_gpu_error(h);
}

extern "C" int32_t sgl_host_timing_wait(uint64_t h) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (sgl_host_gpu_error(h) || !host->timing_busy) return 0;
    if (!drain_queue(host->queue, host->ring[host->timing_first].submitted_fence)) return 0;
    sgl_d3d_queue_reclaim(host->queue);
    return !sgl_host_gpu_error(h);
}

extern "C" uint64_t sgl_host_timing_acquire(uint64_t h, uint32_t *out_slot) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host || !host->timing_capacity || host->timing_busy == SGL_HOST_TIMING_SLOTS) return 0;
    uint32_t idx = (host->timing_first + host->timing_busy) % SGL_HOST_TIMING_SLOTS;
    if (out_slot) *out_slot = idx;
    return d3d_handle(&host->ring[idx]);
}

extern "C" void sgl_host_timing_mark_submitted(uint64_t h, uint32_t slot, uint32_t count) {
    auto *host = d3d_obj<SglD3dHost>(h);
    uint32_t next = 0;
    if (!sgl_host_timing_acquire(h, &next) || slot != next || !count ||
        count > host->timing_capacity || !host->queue->last_submitted)
        return;
    host->ring[slot].submitted_fence = host->queue->last_submitted;
    host->ring[slot].count = count;
    host->timing_busy++;
}

extern "C" uint32_t sgl_host_timing_read(uint64_t h, uint32_t *out_slot, uint64_t *ticks, size_t max_ticks) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host || !host->timing_busy) return 0;
    SglD3dTimingSlot &slot = host->ring[host->timing_first];
    uint64_t done = host->queue->fence->GetCompletedValue();
    if (done < slot.submitted_fence) return 0;
    uint32_t idx = host->timing_first;
    uint32_t n = slot.count;
    host->timing_busy--;
    host->timing_first = (idx + 1) % SGL_HOST_TIMING_SLOTS;
    slot.submitted_fence = 0;
    if (out_slot) *out_slot = idx;
    if (done == UINT64_MAX)
        return static_cast<uint32_t>(sgl_d3d_fail(host->dev, "device removed before timestamp readback"));
    if (sgl_host_gpu_error(h) || !ticks || max_ticks < n) return 0;
    void *mapped = nullptr;
    D3D12_RANGE range{0, static_cast<SIZE_T>(n) * sizeof(uint64_t)};
    if (FAILED(slot.readback->Map(0, &range, &mapped))) {
        sgl_d3d_fail(host->dev, "timestamp readback Map failed");
        return 0;
    }
    std::memcpy(ticks, mapped, static_cast<size_t>(n) * sizeof(uint64_t));
    D3D12_RANGE empty{0, 0};
    slot.readback->Unmap(0, &empty);
    return n;
}

extern "C" uint32_t sgl_host_timing_busy(uint64_t h) { return h ? d3d_obj<SglD3dHost>(h)->timing_busy : 0; }

// DXGI Swapchain
static void destroy_swap_tex(void *p) {
    auto *t = static_cast<SglD3dTexture *>(p);
    com_release(t->res);
}

static void destroy_swap_view(void *p) {
    auto *v = static_cast<SglD3dView *>(p);
    v->dev->rtv_heap.free_range(v->rtv_idx);
    if (v->texture) sgl_d3d_release(v->texture);
}

extern "C" int32_t sgl_host_surface_configure(uint64_t h, uint32_t w, uint32_t height, uint32_t fmt) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host || !host->hwnd || !w || !height) return 0;
    sgl_host_gpu_poll(h, 1);
    if (sgl_host_gpu_error(h)) return 0;
    destroy_swap_images(host);

    // DXGI flip-model swapchains use linear backbuffer format (views may be sRGB).
    DXGI_FORMAT bb_fmt = (fmt == 5) ? DXGI_FORMAT_R16G16B16A16_FLOAT
                       : (fmt == 19) ? DXGI_FORMAT_R10G10B10A2_UNORM
                                     : DXGI_FORMAT_B8G8R8A8_UNORM;
    DXGI_FORMAT view_fmt = (fmt == 4) ? DXGI_FORMAT_B8G8R8A8_UNORM_SRGB : bb_fmt;

    if (!host->swapchain) {
        DXGI_SWAP_CHAIN_DESC1 scd{};
        scd.Width = w;
        scd.Height = height;
        scd.Format = bb_fmt;
        scd.SampleDesc.Count = 1;
        scd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        scd.BufferCount = D3D_SWAP_BUFFERS;
        scd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
        IDXGISwapChain1 *sc1 = nullptr;
        if (FAILED(host->dev->factory->CreateSwapChainForHwnd(host->queue->queue, host->hwnd, &scd,
                                                              nullptr, nullptr, &sc1)))
            return 0;
        host->dev->factory->MakeWindowAssociation(host->hwnd, DXGI_MWA_NO_ALT_ENTER);
        HRESULT hr = sc1->QueryInterface(IID_PPV_ARGS(&host->swapchain));
        sc1->Release();
        if (FAILED(hr)) return 0;
    } else {
        if (FAILED(host->swapchain->ResizeBuffers(D3D_SWAP_BUFFERS, w, height, bb_fmt, 0))) return 0;
    }

    for (UINT i = 0; i < D3D_SWAP_BUFFERS; ++i) {
        ID3D12Resource *buf = nullptr;
        if (FAILED(host->swapchain->GetBuffer(i, IID_PPV_ARGS(&buf)))) {
            destroy_swap_images(host);
            return 0;
        }
        auto *t = new SglD3dTexture();
        sgl_d3d_obj_init(t, 4, host->dev, destroy_swap_tex);
        t->res = buf;
        t->width = w;
        t->height = height;
        t->format = fmt;
        t->dxgi_format = bb_fmt;
        t->rtv_format = view_fmt;
        t->srv_format = view_fmt;
        t->owned = false;
        t->first.committed = D3D12_RESOURCE_STATE_PRESENT;

        auto *v = new SglD3dView();
        sgl_d3d_obj_init(v, 3, host->dev, destroy_swap_view);
        sgl_d3d_retain(t);
        v->texture = t;
        v->format = fmt;
        v->dxgi_format = view_fmt;
        host->swap_images[i].tex = t;
        host->swap_images[i].view = v;
        if (sgl_d3d_view_rtv(v) == UINT32_MAX) {
            destroy_swap_images(host);
            return 0;
        }
    }
    host->swap_w = w;
    host->swap_h = height;
    host->swap_fmt = fmt;
    host->surface_configured = true;
    return 1;
}

extern "C" int32_t sgl_host_surface_recreate_metal(uint64_t h, void *l) { (void)h; (void)l; return 0; }
extern "C" int32_t sgl_host_surface_recreate_xlib(uint64_t h, void *d, uint64_t w) { (void)h; (void)d; (void)w; return 0; }
extern "C" int32_t sgl_host_surface_recreate_wayland(uint64_t h, void *d, void *s) { (void)h; (void)d; (void)s; return 0; }
extern "C" int32_t sgl_host_surface_recreate_win32(uint64_t h, void *hinst, void *hwnd) {
    (void)hinst;
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host) return 0;
    if (host->frame_active) sgl_host_surface_end_frame(h, 0, nullptr, nullptr, nullptr);
    sgl_host_gpu_poll(h, 1);
    if (sgl_host_gpu_error(h)) return 0;
    destroy_swap_images(host);
    com_release(host->swapchain);
    host->hwnd = static_cast<HWND>(hwnd);
    return hwnd != nullptr;
}

extern "C" int32_t sgl_host_surface_begin_frame(uint64_t h, uint64_t *out_enc, uint64_t *out_view) {
    auto *host = d3d_obj<SglD3dHost>(h);
    if (!host || sgl_host_gpu_error(h) || !host->surface_configured || host->frame_active) return -1;
    uint32_t idx = host->swapchain->GetCurrentBackBufferIndex();
    uint64_t enc = sgl_host_encoder_new(h);
    if (!enc) return -1;
    host->swap_index = idx;
    host->frame_active = true;
    host->frame_encoder = enc;
    if (out_enc) *out_enc = enc;
    if (out_view) *out_view = d3d_handle(host->swap_images[idx].view);
    return 1;
}

extern "C" void sgl_host_surface_end_frame(uint64_t h, int32_t present, uint32_t *submitted, uint32_t *presented, uint32_t *ok) {
    auto *host = d3d_obj<SglD3dHost>(h);
    bool sent = false, shown = false;
    if (host && host->frame_active) {
        if (present) {
            auto *enc = d3d_obj<SglD3dEncoder>(host->frame_encoder);
            sgl_d3d_transition(enc, host->swap_images[host->swap_index].tex, D3D12_RESOURCE_STATE_PRESENT, 0);
            sent = submit_encoder(h, host->frame_encoder, false) != 0;
            if (sent) {
                HRESULT hr = host->swapchain->Present(1, 0);
                shown = SUCCEEDED(hr);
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
