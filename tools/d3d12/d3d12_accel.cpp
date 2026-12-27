// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct3D 12 bindless ray maps + DXR Tier 1.1 inline ray tracing (BLAS/TLAS + compaction).
#include "d3d12_internal.h"

uint64_t sgl_d3d_rt_limits(SglD3dDevice *d, uint32_t which) {
    if (which == 17) return d->has_ray_maps ? d->ray_maps_slots : 0;
    if (!d->has_hw_rt) return 0;
    switch (which) {
        case 18: return 1;
        case 19: return 1u << 24;
        case 20: return 4096;
        case 21: return 1u << 24;
        case 22: return 16;
        case 23: return 1;
        default: return 0;
    }
}

extern "C" uint64_t sgl_layout_ray_maps(uint64_t device, uint32_t slots) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d || !d->has_ray_maps || !slots || slots > d->ray_maps_slots) return 0;
    auto *l = new SglD3dLayout();
    sgl_d3d_obj_init(l, 6, d, nullptr);
    l->is_ray_maps = true;
    l->count = 2;
    l->entries[0] = {0, 0, slots * 2, 7, 5, false, false, false, false};
    l->entries[1] = {1, 0, D3D_MAP_SAMPLERS, 7, 3, false, true, false, false};
    return d3d_handle(l);
}

extern "C" uint64_t sgl_group_ray_maps(uint64_t device, uint64_t layout, const uint64_t *views, size_t views_len,
                                       const uint64_t *samplers, size_t samplers_len) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    auto *l = d3d_obj<SglD3dLayout>(layout);
    if (!d || !l || !l->is_ray_maps || !views || !samplers ||
        views_len != l->entries[0].array_count || samplers_len != D3D_MAP_SAMPLERS)
        return 0;

    auto *g = new SglD3dGroup();
    sgl_d3d_obj_init(g, 7, d, nullptr);
    sgl_d3d_retain(l);
    g->layout = l;

    g->csu_base = d->csu_heap.alloc_range(static_cast<uint32_t>(views_len));
    g->csu_count = static_cast<uint32_t>(views_len);
    g->smp_base = d->smp_heap.alloc_range(static_cast<uint32_t>(samplers_len));
    g->smp_count = static_cast<uint32_t>(samplers_len);
    if (g->csu_base == UINT32_MAX || g->smp_base == UINT32_MAX) {
        sgl_d3d_release(g);
        return sgl_d3d_fail(d, "ray_maps descriptor heap exhausted");
    }

    g->refs.reserve(views_len + samplers_len);
    g->views.reserve(views_len);
    for (size_t i = 0; i < views_len; ++i) {
        auto *v = d3d_obj<SglD3dView>(views[i]);
        if (!v) { sgl_d3d_release(g); return 0; }
        sgl_d3d_create_view_srv(d, v, d->csu_heap.cpu(g->csu_base + static_cast<uint32_t>(i)));
        sgl_d3d_retain(v);
        g->refs.push_back(v);
        g->views.push_back({v, D3D12_RESOURCE_STATE_ALL_SHADER_RESOURCE});
    }
    // Naga looks up an array sampler by its binding (1) plus the array index.
    uint32_t indices[1 + D3D_MAP_SAMPLERS]{};
    for (size_t i = 0; i < samplers_len; ++i) {
        auto *s = d3d_obj<SglD3dSampler>(samplers[i]);
        if (!s) { sgl_d3d_release(g); return 0; }
        d->device->CreateSampler(&s->desc, d->smp_heap.cpu(g->smp_base + static_cast<uint32_t>(i)));
        indices[1 + i] = s->heap_idx;
        sgl_d3d_retain(s);
        g->refs.push_back(s);
    }
    if (!g->create_sampler_indices(indices, 1 + D3D_MAP_SAMPLERS)) {
        sgl_d3d_release(g);
        return sgl_d3d_fail(d, "ray_maps sampler index buffer creation failed");
    }
    return d3d_handle(g);
}

static ID3D12Resource *alloc_rt_buf(SglD3dDevice *d, uint64_t size, D3D12_HEAP_TYPE heap_type,
                                    D3D12_RESOURCE_STATES init_state, D3D12_RESOURCE_FLAGS flags) {
    D3D12_HEAP_PROPERTIES hp{};
    hp.Type = heap_type;
    D3D12_RESOURCE_DESC rd{};
    rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    rd.Width = size ? ((size + 255ULL) & ~255ULL) : 256;
    rd.Height = 1; rd.DepthOrArraySize = 1; rd.MipLevels = 1; rd.SampleDesc.Count = 1;
    rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    rd.Flags = flags;
    ID3D12Resource *res = nullptr;
    if (FAILED(d->device->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd, init_state,
                                                  nullptr, IID_PPV_ARGS(&res))))
        return nullptr;
    return res;
}

bool sgl_d3d_ensure_scratch(SglD3dDevice *d, uint64_t size) {
    if (d->accel_scratch && d->accel_scratch_size >= size) return true;
    com_release(d->accel_scratch);
    d->accel_scratch = alloc_rt_buf(d, size, D3D12_HEAP_TYPE_DEFAULT,
                                    D3D12_RESOURCE_STATE_COMMON, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    if (!d->accel_scratch) return false;
    d->accel_scratch_size = size;
    return true;
}

static D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAGS dxr_flags(uint32_t f) {
    UINT out = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_NONE;
    if (f & 1u) out |= D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_ALLOW_COMPACTION;
    if (f & 2u) out |= D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_TRACE;
    if (f & 4u) out |= D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_BUILD;
    if (f & 8u) out |= D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_ALLOW_UPDATE;
    return static_cast<D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAGS>(out);
}

static void destroy_blas(void *p) {
    auto *b = static_cast<SglD3dBlas *>(p);
    com_release(b->compact_info_buf);
    com_release(b->res);
}

extern "C" uint64_t sgl_blas_create(uint64_t device, const uint32_t *geometries, size_t geom_words, uint32_t flags) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d || !d->has_hw_rt || !geometries || !geom_words || (geom_words % 3) != 0) return 0;
    uint32_t gc = static_cast<uint32_t>(geom_words / 3);
    std::vector<D3D12_RAYTRACING_GEOMETRY_DESC> gds(gc);
    for (uint32_t i = 0; i < gc; ++i) {
        gds[i] = {};
        gds[i].Type = D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;
        gds[i].Triangles.VertexCount = geometries[i * 3];
        gds[i].Triangles.VertexFormat = DXGI_FORMAT_R32G32B32_FLOAT;
        gds[i].Triangles.IndexCount = geometries[i * 3 + 1];
        gds[i].Triangles.IndexFormat = geometries[i * 3 + 1] ? DXGI_FORMAT_R32_UINT : DXGI_FORMAT_UNKNOWN;
    }
    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS inputs{};
    inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
    inputs.Flags = dxr_flags(flags);
    inputs.NumDescs = gc;
    inputs.DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;
    inputs.pGeometryDescs = gds.data();

    D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO info{};
    d->device->GetRaytracingAccelerationStructurePrebuildInfo(&inputs, &info);
    if (!info.ResultDataMaxSizeInBytes) return 0;

    auto *b = new SglD3dBlas();
    sgl_d3d_obj_init(b, 12, d, destroy_blas);
    b->flags = flags;
    b->scratch_size = info.ScratchDataSizeInBytes;
    b->res = alloc_rt_buf(d, info.ResultDataMaxSizeInBytes, D3D12_HEAP_TYPE_DEFAULT,
                          D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE,
                          D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    if (!b->res) { sgl_d3d_release(b); return sgl_d3d_fail(d, "BLAS alloc failed"); }
    b->gpu_addr = b->res->GetGPUVirtualAddress();
    return d3d_handle(b);
}

extern "C" void sgl_blas_prepare_compact(uint64_t blas_h) {
    auto *b = d3d_obj<SglD3dBlas>(blas_h);
    if (!b || !(b->flags & 1u) || b->compact_state.load() == 2) return;
    SglD3dDevice *d = b->dev;
    ID3D12Resource *gpu_info = alloc_rt_buf(d, sizeof(UINT64), D3D12_HEAP_TYPE_DEFAULT,
                                            D3D12_RESOURCE_STATE_UNORDERED_ACCESS,
                                            D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    ID3D12Resource *rb_info = alloc_rt_buf(d, sizeof(UINT64), D3D12_HEAP_TYPE_READBACK,
                                           D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_FLAG_NONE);
    if (!gpu_info || !rb_info) { com_release(gpu_info); com_release(rb_info); return; }

    ID3D12CommandAllocator *alloc = nullptr;
    ID3D12GraphicsCommandList4 *list = nullptr;
    if (SUCCEEDED(d->device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&alloc))) &&
        SUCCEEDED(d->device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, nullptr, IID_PPV_ARGS(&list)))) {
        D3D12_RAYTRACING_ACCELERATION_STRUCTURE_POSTBUILD_INFO_DESC pbi{
            gpu_info->GetGPUVirtualAddress(),
            D3D12_RAYTRACING_ACCELERATION_STRUCTURE_POSTBUILD_INFO_COMPACTED_SIZE,
        };
        list->EmitRaytracingAccelerationStructurePostbuildInfo(&pbi, 1, &b->gpu_addr);
        D3D12_RESOURCE_BARRIER bar{};
        bar.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        bar.Transition = {gpu_info, D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,
                          D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE};
        list->ResourceBarrier(1, &bar);
        list->CopyResource(rb_info, gpu_info);
        list->Close();
        ID3D12CommandList *cl[] = {list};
        d->queue->queue->ExecuteCommandLists(1, cl);
        uint64_t fv = d->queue->next_fence.fetch_add(1);
        d->queue->queue->Signal(d->queue->fence, fv);
        if (d->queue->fence->GetCompletedValue() < fv) {
            d->queue->fence->SetEventOnCompletion(fv, d->queue->fence_event);
            WaitForSingleObject(d->queue->fence_event, INFINITE);
        }
        void *p = nullptr;
        D3D12_RANGE rng{0, sizeof(UINT64)};
        if (SUCCEEDED(rb_info->Map(0, &rng, &p))) {
            b->compacted_size = *static_cast<const uint64_t *>(p);
            D3D12_RANGE empty{0, 0};
            rb_info->Unmap(0, &empty);
            if (b->compacted_size > 0) b->compact_state.store(2);
        }
    }
    com_release(list);
    com_release(alloc);
    com_release(rb_info);
    com_release(gpu_info);
}

extern "C" uint32_t sgl_blas_compact_status(uint64_t blas_h) {
    auto *b = d3d_obj<SglD3dBlas>(blas_h);
    return b ? b->compact_state.load() : 0;
}

extern "C" uint64_t sgl_blas_compact(uint64_t queue_h, uint64_t blas_h) {
    auto *q = d3d_obj<SglD3dQueue>(queue_h);
    auto *src = d3d_obj<SglD3dBlas>(blas_h);
    if (!q || !src || src->compact_state.load() != 2 || !src->compacted_size) return 0;
    SglD3dDevice *d = q->dev;

    auto *dst = new SglD3dBlas();
    sgl_d3d_obj_init(dst, 12, d, destroy_blas);
    dst->flags = src->flags;
    dst->compacted_size = src->compacted_size;
    dst->compact_state.store(2);
    dst->res = alloc_rt_buf(d, src->compacted_size, D3D12_HEAP_TYPE_DEFAULT,
                            D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE,
                            D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    if (!dst->res) { sgl_d3d_release(dst); return 0; }
    dst->gpu_addr = dst->res->GetGPUVirtualAddress();

    ID3D12CommandAllocator *alloc = nullptr;
    ID3D12GraphicsCommandList4 *list = nullptr;
    if (SUCCEEDED(d->device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&alloc))) &&
        SUCCEEDED(d->device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, nullptr, IID_PPV_ARGS(&list)))) {
        list->CopyRaytracingAccelerationStructure(dst->gpu_addr, src->gpu_addr,
                                                  D3D12_RAYTRACING_ACCELERATION_STRUCTURE_COPY_MODE_COMPACT);
        sgl_d3d_uav_barrier(list);
        list->Close();
        ID3D12CommandList *cl[] = {list};
        q->queue->ExecuteCommandLists(1, cl);
        uint64_t fv = q->next_fence.fetch_add(1);
        q->queue->Signal(q->fence, fv);
        if (q->fence->GetCompletedValue() < fv) {
            q->fence->SetEventOnCompletion(fv, q->fence_event);
            WaitForSingleObject(q->fence_event, INFINITE);
        }
    }
    com_release(list);
    com_release(alloc);
    return d3d_handle(dst);
}

static void destroy_tlas(void *p) {
    auto *t = static_cast<SglD3dTlas *>(p);
    if (t->inst_buf && t->inst_mapped) t->inst_buf->Unmap(0, nullptr);
    com_release(t->inst_buf);
    com_release(t->res);
}

extern "C" uint64_t sgl_tlas_create(uint64_t device, uint32_t max_instances, uint32_t flags) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d || !d->has_hw_rt || !max_instances) return 0;

    D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS inputs{};
    inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
    inputs.Flags = dxr_flags(flags);
    inputs.NumDescs = max_instances;
    inputs.DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;

    D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO info{};
    d->device->GetRaytracingAccelerationStructurePrebuildInfo(&inputs, &info);
    if (!info.ResultDataMaxSizeInBytes) return 0;

    auto *t = new SglD3dTlas();
    sgl_d3d_obj_init(t, 13, d, destroy_tlas);
    t->max_instances = max_instances;
    t->flags = flags;
    t->scratch_size = info.ScratchDataSizeInBytes;
    t->res = alloc_rt_buf(d, info.ResultDataMaxSizeInBytes, D3D12_HEAP_TYPE_DEFAULT,
                          D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE,
                          D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    t->inst_buf = alloc_rt_buf(d, static_cast<uint64_t>(max_instances) * sizeof(D3D12_RAYTRACING_INSTANCE_DESC),
                               D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ, D3D12_RESOURCE_FLAG_NONE);
    D3D12_RANGE empty{0, 0};
    if (!t->res || !t->inst_buf || FAILED(t->inst_buf->Map(0, &empty, &t->inst_mapped))) {
        sgl_d3d_release(t);
        return sgl_d3d_fail(d, "TLAS alloc failed");
    }
    t->gpu_addr = t->res->GetGPUVirtualAddress();
    return d3d_handle(t);
}

extern "C" void sgl_build_accel(uint64_t enc_h, const uint64_t *blas_handles, size_t blas_count,
                                const uint32_t *blas_geom_counts, size_t blas_geom_counts_len,
                                const uint64_t *blas_geom_words, size_t blas_geom_words_len,
                                uint64_t tlas_h, const uint64_t *tlas_blas, size_t tlas_count,
                                const uint32_t *tlas_meta, size_t tlas_meta_len,
                                const float *tlas_transforms, size_t tlas_transforms_len) {
    auto *enc = d3d_obj<SglD3dEncoder>(enc_h);
    if (!enc || !enc->dev->has_hw_rt) return;
    SglD3dDevice *d = enc->dev;

    if (blas_count && blas_handles && blas_geom_counts && blas_geom_counts_len == blas_count) {
        size_t woff = 0;
        for (size_t i = 0; i < blas_count; ++i) {
            auto *b = d3d_obj<SglD3dBlas>(blas_handles[i]);
            uint32_t gc = blas_geom_counts[i];
            if (!b || !gc || woff + static_cast<size_t>(gc) * 8 > blas_geom_words_len) return;
            if (!sgl_d3d_ensure_scratch(d, b->scratch_size)) return;

            std::vector<D3D12_RAYTRACING_GEOMETRY_DESC> gds(gc);
            for (uint32_t g = 0; g < gc; ++g) {
                const uint64_t *w = blas_geom_words + woff + static_cast<size_t>(g) * 8;
                auto *vb = d3d_obj<SglD3dBuffer>(w[0]);
                uint64_t stride = w[1], first_v = w[2], vcount = w[3];
                auto *ib = d3d_obj<SglD3dBuffer>(w[4]);
                uint64_t first_i = w[5], icount = w[6], gflags = w[7];
                if (!vb) return;
                sgl_d3d_transition(enc, vb, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
                sgl_d3d_encoder_ref(enc, vb);
                if (ib) {
                    sgl_d3d_transition(enc, ib, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
                    sgl_d3d_encoder_ref(enc, ib);
                }
                gds[g] = {};
                gds[g].Type = D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;
                gds[g].Flags = (gflags & 1u) ? D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE : D3D12_RAYTRACING_GEOMETRY_FLAG_NONE;
                gds[g].Triangles.VertexBuffer = {vb->gpu_addr + first_v * stride, stride};
                gds[g].Triangles.VertexCount = static_cast<UINT>(vcount);
                gds[g].Triangles.VertexFormat = DXGI_FORMAT_R32G32B32_FLOAT;
                if (ib) {
                    gds[g].Triangles.IndexBuffer = ib->gpu_addr + first_i * 4;
                    gds[g].Triangles.IndexCount = static_cast<UINT>(icount);
                    gds[g].Triangles.IndexFormat = DXGI_FORMAT_R32_UINT;
                }
            }
            woff += static_cast<size_t>(gc) * 8;

            D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC bd{};
            bd.DestAccelerationStructureData = b->gpu_addr;
            bd.ScratchAccelerationStructureData = d->accel_scratch->GetGPUVirtualAddress();
            bd.Inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
            bd.Inputs.Flags = dxr_flags(b->flags);
            bd.Inputs.NumDescs = gc;
            bd.Inputs.DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;
            bd.Inputs.pGeometryDescs = gds.data();
            enc->list->BuildRaytracingAccelerationStructure(&bd, 0, nullptr);
            sgl_d3d_uav_barrier(enc->list);
            sgl_d3d_encoder_ref(enc, b);
        }
    }

    if (tlas_h) {
        auto *t = d3d_obj<SglD3dTlas>(tlas_h);
        if (!t || tlas_count > t->max_instances ||
            (tlas_count && (!tlas_blas || !tlas_meta || tlas_meta_len < tlas_count * 2 ||
                            !tlas_transforms || tlas_transforms_len < tlas_count * 12)))
            return;
        if (!sgl_d3d_ensure_scratch(d, t->scratch_size)) return;

        auto *insts = static_cast<D3D12_RAYTRACING_INSTANCE_DESC *>(t->inst_mapped);
        for (size_t i = 0; i < tlas_count; ++i) {
            auto *b = d3d_obj<SglD3dBlas>(tlas_blas[i]);
            if (!b) return;
            sgl_d3d_encoder_ref(enc, b);
            std::memset(&insts[i], 0, sizeof(insts[i]));
            const float *m = tlas_transforms + i * 12;
            for (int r = 0; r < 3; ++r)
                for (int c = 0; c < 4; ++c)
                    insts[i].Transform[r][c] = m[r * 4 + c];
            insts[i].InstanceID = tlas_meta[i * 2] & 0x00ffffffu;
            insts[i].InstanceMask = tlas_meta[i * 2 + 1] & 0xffu;
            insts[i].AccelerationStructure = b->gpu_addr;
        }
        D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC td{};
        td.DestAccelerationStructureData = t->gpu_addr;
        td.ScratchAccelerationStructureData = d->accel_scratch->GetGPUVirtualAddress();
        td.Inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
        td.Inputs.Flags = dxr_flags(t->flags);
        td.Inputs.NumDescs = static_cast<UINT>(tlas_count);
        td.Inputs.DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;
        td.Inputs.InstanceDescs = t->inst_buf->GetGPUVirtualAddress();
        enc->list->BuildRaytracingAccelerationStructure(&td, 0, nullptr);
        sgl_d3d_uav_barrier(enc->list);
        sgl_d3d_encoder_ref(enc, t);
    }
}

extern "C" uint64_t sgl_metalfx_create(uint64_t d, uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                                       uint32_t cf, uint32_t df, uint32_t mf, uint32_t of) {
    (void)d; (void)iw; (void)ih; (void)ow; (void)oh; (void)cf; (void)df; (void)mf; (void)of;
    return 0;
}

extern "C" uint32_t sgl_metalfx_encode(uint64_t enc, uint64_t sc, uint64_t c, uint64_t d, uint64_t m, uint64_t o,
                                       float jx, float jy, float msx, float msy, uint32_t reset) {
    (void)enc; (void)sc; (void)c; (void)d; (void)m; (void)o;
    (void)jx; (void)jy; (void)msx; (void)msy; (void)reset;
    return 0;
}
