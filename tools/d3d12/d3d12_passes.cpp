// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct3D 12 command recording: resource barriers, transfers, render/compute passes, indirect draws.
#include "d3d12_internal.h"

void sgl_d3d_encoder_ref(SglD3dEncoder *enc, void *obj) {
    if (!enc || !obj) return;
    sgl_d3d_retain(obj);
    enc->refs.push_back(static_cast<SglD3dObj *>(obj));
}

void SglD3dResource::barrier(ID3D12GraphicsCommandList *list, uint32_t index,
                             D3D12_RESOURCE_STATES before, D3D12_RESOURCE_STATES after) {
    if (before == after) return;
    D3D12_RESOURCE_BARRIER b{};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition.pResource = res;
    b.Transition.Subresource = index;
    b.Transition.StateBefore = before;
    b.Transition.StateAfter = after;
    list->ResourceBarrier(1, &b);
}

void SglD3dResource::begin_upload(ID3D12GraphicsCommandList *list, uint32_t index) {
    barrier(list, index, state(index).committed, D3D12_RESOURCE_STATE_COPY_DEST);
}

void SglD3dResource::finish_upload(ID3D12GraphicsCommandList *list, uint32_t index) {
    // Queue writes precede recorded commands, even if the encoder is dropped.
    barrier(list, index, D3D12_RESOURCE_STATE_COPY_DEST, state(index).committed);
}

void sgl_d3d_transition(SglD3dEncoder *enc, SglD3dResource *resource, D3D12_RESOURCE_STATES dst, uint32_t index) {
    auto &s = resource->state(index);
    if (!s.owner) {
        s.owner = enc;
        s.pending = s.committed;
        s.next = enc->resources;
        enc->resources = &s;
    } else if (s.owner != enc) {
        sgl_d3d_fail(enc->dev, "subresource in use by another unsubmitted encoder");
        return;
    }
    resource->barrier(enc->list, index, s.pending, dst);
    s.pending = dst;
}

void sgl_d3d_transition(SglD3dEncoder *enc, SglD3dBuffer *buf, D3D12_RESOURCE_STATES dst) {
    // Upload/readback heaps have fixed states in D3D12.
    if (buf && (buf->usage & 3u) == 0)
        sgl_d3d_transition(enc, buf, dst, 0);
}

static void transition_view(SglD3dEncoder *enc, SglD3dView *v, D3D12_RESOURCE_STATES dst, uint32_t plane = 0) {
    auto *t = v->texture;
    // SRVs span a mip range. Attachments and UAVs name one mip.
    uint32_t mips = dst == D3D12_RESOURCE_STATE_ALL_SHADER_RESOURCE ? v->mips : 1;
    // A read-only depth attachment may also be sampled by the same draw.
    if (t->is_depth && (t->usage & 16u) &&
        (dst == D3D12_RESOURCE_STATE_ALL_SHADER_RESOURCE || dst == D3D12_RESOURCE_STATE_DEPTH_READ))
        dst = D3D12_RESOURCE_STATE_DEPTH_READ | D3D12_RESOURCE_STATE_ALL_SHADER_RESOURCE;
    for (uint32_t layer = 0; layer < v->layers; ++layer) {
        uint32_t base = t->index(v->base_mip, v->base_layer + layer, plane);
        for (uint32_t mip = 0; mip < mips; ++mip)
            sgl_d3d_transition(enc, t, dst, base + mip);
    }
}

void sgl_d3d_uav_barrier(ID3D12GraphicsCommandList *list) {
    if (!list) return;
    D3D12_RESOURCE_BARRIER b{};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
    list->ResourceBarrier(1, &b);
}

extern "C" void sgl_copy_buffer(uint64_t enc_h, uint64_t src_h, uint64_t src_off, uint64_t dst_h, uint64_t dst_off, uint64_t size) {
    auto *enc = d3d_obj<SglD3dEncoder>(enc_h);
    auto *src = d3d_obj<SglD3dBuffer>(src_h);
    auto *dst = d3d_obj<SglD3dBuffer>(dst_h);
    if (!enc || !src || !dst || !size) return;
    if (src_off > src->size || size > src->size - src_off || dst_off > dst->size || size > dst->size - dst_off) return;
    sgl_d3d_transition(enc, src, D3D12_RESOURCE_STATE_COPY_SOURCE);
    sgl_d3d_transition(enc, dst, D3D12_RESOURCE_STATE_COPY_DEST);
    enc->list->CopyBufferRegion(dst->res, dst_off, src->res, src_off, size);
    sgl_d3d_encoder_ref(enc, src);
    sgl_d3d_encoder_ref(enc, dst);
}

extern "C" void sgl_clear_buffer(uint64_t enc_h, uint64_t buf_h, uint64_t offset, uint64_t size) {
    auto *enc = d3d_obj<SglD3dEncoder>(enc_h);
    auto *b = d3d_obj<SglD3dBuffer>(buf_h);
    if (!enc || !b || offset >= b->size || !size) return;
    if (size == UINT64_MAX) size = b->size - offset;
    if (size > b->size - offset) return;
    // Clears are ordered encoder commands. The immutable source can be
    // shared by all command lists until the device drains at shutdown.
    auto *&zeros = enc->dev->zero_upload;
    if (!zeros) {
        zeros = d3d_obj<SglD3dBuffer>(sgl_buffer(d3d_handle(enc->dev), 1024 * 1024, 2u | 4u));
        if (!zeros) return;
        std::memset(zeros->mapped, 0, static_cast<size_t>(zeros->size));
    }
    sgl_d3d_transition(enc, b, D3D12_RESOURCE_STATE_COPY_DEST);
    while (size) {
        uint64_t bytes = size < zeros->size ? size : zeros->size;
        enc->list->CopyBufferRegion(b->res, offset, zeros->res, 0, bytes);
        offset += bytes;
        size -= bytes;
    }
    sgl_d3d_encoder_ref(enc, b);
}

static void copy_texture_at(uint64_t enc_h, uint64_t src_h, uint32_t sm, uint32_t sl,
                            uint64_t dst_h, uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers,
                            uint32_t sx, uint32_t sy, uint32_t dx, uint32_t dy) {
    auto *enc = d3d_obj<SglD3dEncoder>(enc_h);
    auto *src = d3d_obj<SglD3dTexture>(src_h);
    auto *dst = d3d_obj<SglD3dTexture>(dst_h);
    if (!enc || !src || !dst || !w || !h || !layers ||
        !src->contains(sm, sl, layers) || !dst->contains(dm, dl, layers) ||
        src->has_stencil() != dst->has_stencil()) return;
    const bool full = src->is_depth || dst->is_depth || src->samples > 1 || dst->samples > 1;
    if (full && (sx || sy || dx || dy || w != std::max(1u, src->width >> sm) || h != std::max(1u, src->height >> sm))) return;
    for (uint32_t i = 0; i < layers; ++i) {
        D3D12_TEXTURE_COPY_LOCATION sloc{}, dloc{};
        sloc.pResource = src->res;
        sloc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        dloc.pResource = dst->res;
        dloc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        D3D12_BOX box{sx, sy, src->is_3d ? (sl + i) : 0, sx + w, sy + h, src->is_3d ? (sl + i + 1) : 1};
        for (uint32_t plane = 0; plane < (src->has_stencil() ? 2u : 1u); ++plane) {
            sloc.SubresourceIndex = src->index(sm, sl + i, plane);
            dloc.SubresourceIndex = dst->index(dm, dl + i, plane);
            sgl_d3d_transition(enc, src, D3D12_RESOURCE_STATE_COPY_SOURCE, sloc.SubresourceIndex);
            sgl_d3d_transition(enc, dst, D3D12_RESOURCE_STATE_COPY_DEST, dloc.SubresourceIndex);
            enc->list->CopyTextureRegion(&dloc, dx, dy, dst->is_3d ? (dl + i) : 0, &sloc, full ? nullptr : &box);
        }
    }
    sgl_d3d_encoder_ref(enc, src);
    sgl_d3d_encoder_ref(enc, dst);
}

extern "C" void sgl_copy_texture(uint64_t enc_h, uint64_t src_h, uint32_t sm, uint32_t sl,
                                 uint64_t dst_h, uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers) {
    copy_texture_at(enc_h, src_h, sm, sl, dst_h, dm, dl, w, h, layers, 0, 0, 0, 0);
}

extern "C" void sgl_copy_texture_region(uint64_t encoder, uint64_t src, uint64_t dst, uint32_t mip, uint32_t sx, uint32_t sy,
                             uint32_t dx, uint32_t dy, uint32_t w, uint32_t h) {
    copy_texture_at(encoder, src, mip, 0, dst, mip, 0, w, h, 1, sx, sy, dx, dy);
}

extern "C" void sgl_copy_texture_to_buffer(uint64_t enc_h, uint64_t src_h, uint32_t mip, uint32_t layer,
                                           uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                           uint64_t dst_h, uint64_t offset, uint32_t pitch, uint32_t rows) {
    (void)rows;
    auto *enc = d3d_obj<SglD3dEncoder>(enc_h);
    auto *t = d3d_obj<SglD3dTexture>(src_h);
    auto *b = d3d_obj<SglD3dBuffer>(dst_h);
    if (!enc || !t || !b || !w || !h || !t->contains(mip, layer, 1) || t->samples != 1) return;
    // Depth copies must cover a full subresource with a null source box.
    // Only D32_FLOAT has a single plane backed by R32_TYPELESS.
    if (t->is_depth) {
        uint32_t mw = t->width >> mip, mh = t->height >> mip;
        if (t->rtv_format != DXGI_FORMAT_D32_FLOAT || x || y ||
            w != (mw ? mw : 1u) || h != (mh ? mh : 1u)) return;
    }
    uint32_t block = t->format >= 24 ? 4u : 1u;
    uint32_t cw = (w + block - 1) / block * block;
    uint32_t ch = (h + block - 1) / block * block;
    D3D12_TEXTURE_COPY_LOCATION sloc{}, dloc{};
    sloc.pResource = t->res;
    sloc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    sloc.SubresourceIndex = t->index(mip, layer);
    sgl_d3d_transition(enc, t, D3D12_RESOURCE_STATE_COPY_SOURCE, sloc.SubresourceIndex);
    sgl_d3d_transition(enc, b, D3D12_RESOURCE_STATE_COPY_DEST);

    dloc.pResource = b->res;
    dloc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    dloc.PlacedFootprint.Offset = offset;
    dloc.PlacedFootprint.Footprint.Format = t->is_depth ? t->dxgi_format : t->rtv_format;
    dloc.PlacedFootprint.Footprint.Width = cw;
    dloc.PlacedFootprint.Footprint.Height = ch;
    dloc.PlacedFootprint.Footprint.Depth = 1;
    dloc.PlacedFootprint.Footprint.RowPitch = pitch;

    D3D12_BOX box{x, y, t->is_3d ? layer : 0, x + cw, y + ch, t->is_3d ? (layer + 1) : 1};
    enc->list->CopyTextureRegion(&dloc, 0, 0, 0, &sloc, t->is_depth ? nullptr : &box);
    sgl_d3d_encoder_ref(enc, t);
    sgl_d3d_encoder_ref(enc, b);
}

static void record_timestamp(ID3D12GraphicsCommandList *list, SglD3dTimingSlot *slot, uint32_t idx) {
    if (!list || !slot || !slot->heap || idx == UINT32_MAX) return;
    list->EndQuery(slot->heap, D3D12_QUERY_TYPE_TIMESTAMP, idx);
    list->ResolveQueryData(slot->heap, D3D12_QUERY_TYPE_TIMESTAMP, idx, 1, slot->readback,
                           static_cast<UINT64>(idx) * sizeof(uint64_t));
}

extern "C" uint64_t sgl_begin_render_3d(uint64_t enc_h, const uint64_t *views, size_t n,
                                        const uint64_t *resolves, size_t rn,
                                        const uint32_t *ops, size_t on, const float *clears, size_t cn,
                                        uint64_t depth_h, const uint32_t *z, size_t zn,
                                        float depth_clear, uint32_t stencil_clear,
                                        uint64_t query, uint32_t start, uint32_t end) {
    auto *enc = d3d_obj<SglD3dEncoder>(enc_h);
    if (!enc || enc->pass.active ||
        !valid_pass(views, n, rn, ops, on, cn, depth_h, z, zn, depth_clear))
        return 0;

    D3D12_CPU_DESCRIPTOR_HANDLE rtvs[D3D_MAX_COLORS]{};
    uint32_t pw = 0, ph = 0, res_cnt = 0;
    enc->pass = {};
    enc->pass.enc = enc;
    enc->pass.is_compute = false;
    enc->pass.active = true;
    enc->pass.timing = d3d_obj<SglD3dTimingSlot>(query);
    enc->pass.timing_end = end;

    for (size_t i = 0; i < n; ++i) {
        if (!views[i]) {
            rtvs[i] = enc->dev->null_rtv;
            continue;
        }
        auto *v = d3d_obj<SglD3dView>(views[i]);
        if (!v) return 0;
        if (!pw) {
            pw = v->texture->width >> v->base_mip; if (!pw) pw = 1;
            ph = v->texture->height >> v->base_mip; if (!ph) ph = 1;
        }
        uint32_t ri = sgl_d3d_view_rtv(v);
        if (ri == UINT32_MAX) return 0;
        rtvs[i] = enc->dev->rtv_heap.cpu(ri);
        transition_view(enc, v, D3D12_RESOURCE_STATE_RENDER_TARGET);
        if (!ops[i * 2]) enc->list->ClearRenderTargetView(rtvs[i], clears + i * 4, 0, nullptr);
        sgl_d3d_encoder_ref(enc, v);
        if (rn && resolves[i]) {
            auto *rv = d3d_obj<SglD3dView>(resolves[i]);
            if (rv) {
                if (v->layers != rv->layers) return 0;
                enc->pass.resolve_src[res_cnt] = v;
                enc->pass.resolve_dst[res_cnt] = rv;
                res_cnt++;
                sgl_d3d_encoder_ref(enc, rv);
            }
        }
    }
    enc->pass.resolve_count = res_cnt;

    D3D12_CPU_DESCRIPTOR_HANDLE dsv{};
    bool has_dsv = false;
    if (depth_h) {
        auto *dv = d3d_obj<SglD3dView>(depth_h);
        if (!dv) return 0;
        if (!pw) {
            pw = dv->texture->width >> dv->base_mip; if (!pw) pw = 1;
            ph = dv->texture->height >> dv->base_mip; if (!ph) ph = 1;
        }
        const uint32_t *sz = zn == 6 ? z + 3 : z;
        bool d_ro = z[2] != 0;
        bool s_ro = dv->texture->has_stencil() && sz[2] != 0;
        D3D12_DSV_FLAGS flags = D3D12_DSV_FLAG_NONE;
        if (d_ro) flags |= D3D12_DSV_FLAG_READ_ONLY_DEPTH;
        if (s_ro) flags |= D3D12_DSV_FLAG_READ_ONLY_STENCIL;
        uint32_t di = sgl_d3d_view_dsv(dv, flags);
        if (di == UINT32_MAX) return 0;
        dsv = enc->dev->dsv_heap.cpu(di);
        has_dsv = true;
        transition_view(enc, dv, d_ro ? D3D12_RESOURCE_STATE_DEPTH_READ : D3D12_RESOURCE_STATE_DEPTH_WRITE);
        D3D12_CLEAR_FLAGS cflags = static_cast<D3D12_CLEAR_FLAGS>(0);
        if (!d_ro && !z[0] && dv->format != 22) cflags = static_cast<D3D12_CLEAR_FLAGS>(cflags | D3D12_CLEAR_FLAG_DEPTH);
        if (dv->texture->has_stencil()) {
            transition_view(enc, dv, s_ro ? D3D12_RESOURCE_STATE_DEPTH_READ : D3D12_RESOURCE_STATE_DEPTH_WRITE, 1);
            if (!s_ro && !sz[0]) cflags = static_cast<D3D12_CLEAR_FLAGS>(cflags | D3D12_CLEAR_FLAG_STENCIL);
        }
        if (cflags) enc->list->ClearDepthStencilView(dsv, cflags, depth_clear, static_cast<UINT8>(stencil_clear), 0, nullptr);
        sgl_d3d_encoder_ref(enc, dv);
    }

    record_timestamp(enc->list, enc->pass.timing, start);
    enc->list->OMSetRenderTargets(static_cast<UINT>(n), n ? rtvs : nullptr, FALSE, has_dsv ? &dsv : nullptr);

    D3D12_VIEWPORT vp{0.0f, 0.0f, static_cast<float>(pw), static_cast<float>(ph), 0.0f, 1.0f};
    D3D12_RECT sc{0, 0, static_cast<LONG>(pw), static_cast<LONG>(ph)};
    enc->list->RSSetViewports(1, &vp);
    enc->list->RSSetScissorRects(1, &sc);
    enc->pass.width = pw;
    enc->pass.height = ph;
    return d3d_handle(&enc->pass);
}

extern "C" uint64_t sgl_begin(uint64_t enc, uint64_t color, uint64_t depth, uint64_t resolve,
                              uint32_t load, uint32_t store, uint64_t query, uint32_t start, uint32_t end) {
    uint32_t ops[2] = {load, store};
    float clears[4] = {0, 0, 0, 1};
    uint32_t zops[3] = {load, store, 0};
    return sgl_begin_render_3d(enc, color ? &color : nullptr, color ? 1 : 0,
                               resolve ? &resolve : nullptr, resolve ? 1 : 0,
                               color ? ops : nullptr, color ? 2 : 0,
                               color ? clears : nullptr, color ? 4 : 0,
                               depth, depth ? zops : nullptr, depth ? 3 : 0, 1.0f, 0, query, start, end);
}

extern "C" uint64_t sgl_begin_mrt(uint64_t enc, const uint64_t *views, size_t count,
                                  const uint32_t *ops, size_t op_count, const float *clears, size_t clear_count,
                                  uint64_t depth, uint32_t depth_load, uint32_t depth_store) {
    uint32_t zops[3] = {depth_load, depth_store, 0};
    return sgl_begin_render_3d(enc, views, count, nullptr, 0, ops, op_count, clears, clear_count,
                               depth, depth ? zops : nullptr, depth ? 3 : 0, 1.0f, 0, 0, UINT32_MAX, UINT32_MAX);
}

extern "C" void sgl_set_viewport(uint64_t p, float x, float y, float w, float h, float min_d, float max_d) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute) return;
    D3D12_VIEWPORT vp{x, y, w, h, min_d, max_d};
    pass->enc->list->RSSetViewports(1, &vp);
}

extern "C" void sgl_set_scissor(uint64_t p, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute) return;
    D3D12_RECT rc{static_cast<LONG>(x), static_cast<LONG>(y), static_cast<LONG>(x + w), static_cast<LONG>(y + h)};
    pass->enc->list->RSSetScissorRects(1, &rc);
}

extern "C" void sgl_set_stencil_ref(uint64_t p, uint32_t ref) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute) return;
    pass->enc->list->OMSetStencilRef(ref);
}

extern "C" void sgl_set_blend_constant(uint64_t p, float r, float g, float b, float a) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute) return;
    float c[4] = {r, g, b, a};
    pass->enc->list->OMSetBlendFactor(c);
}

// SGL allows binding a stream before its pipeline. D3D12 takes the
// pipeline's stride on the vertex view, so rebind when that stride changes.
static void bind_vertex_stream(SglD3dPass *pass, UINT slot) {
    auto &view = pass->vertices[slot];
    if (!view.BufferLocation || !pass->rpipe) return;
    UINT stride = pass->rpipe->strides[slot];
    if (!stride || view.StrideInBytes == stride) return;
    view.StrideInBytes = stride;
    pass->enc->list->IASetVertexBuffers(slot, 1, &view);
}

extern "C" void sgl_set_pipeline(uint64_t p, uint64_t pipe_h) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *rp = d3d_obj<SglD3dRenderPipeline>(pipe_h);
    if (!pass || !pass->active || pass->is_compute || !rp) return;
    pass->rpipe = rp;
    pass->dirty_groups = 0xfu;
    pass->enc->list->SetGraphicsRootSignature(rp->root_sig);
    pass->enc->list->SetPipelineState(rp->pso);
    pass->enc->list->IASetPrimitiveTopology(rp->topology);
    for (UINT slot = 0; slot < MAX_SLOTS; ++slot) bind_vertex_stream(pass, slot);
    sgl_d3d_encoder_ref(pass->enc, rp);
}

extern "C" void sgl_set_group_dynamic(uint64_t p, uint32_t slot, uint64_t g_h, const uint32_t *offsets, size_t count) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *g = d3d_obj<SglD3dGroup>(g_h);
    if (!pass || !pass->active || slot >= D3D_MAX_GROUPS || !g || count > D3D_MAX_ENTRIES) return;
    pass->groups[slot] = g;
    pass->dyn_counts[slot] = static_cast<uint32_t>(count);
    if (count && offsets) std::memcpy(pass->dyn_offsets[slot], offsets, count * sizeof(uint32_t));
    pass->dirty_groups |= static_cast<uint8_t>(1u << slot);
    sgl_d3d_encoder_ref(pass->enc, g);
}

extern "C" void sgl_set_group(uint64_t p, uint32_t slot, uint64_t g) { sgl_set_group_dynamic(p, slot, g, nullptr, 0); }

static void flush_groups(SglD3dPass *pass) {
    if (!pass->dirty_groups) return;
    const auto &rmap = pass->is_compute ? pass->cpipe->root_map : pass->rpipe->root_map;
    SglD3dDevice *d = pass->enc->dev;
    ID3D12GraphicsCommandList4 *list = pass->enc->list;

    // Groups persist across pipeline changes. Only the current root signature
    // can require a transition, even if an old group still names the resource.
    uint32_t transitioned = 0;
    for (const SglD3dRootBinding &rb : rmap) {
        SglD3dGroup *g = pass->groups[rb.group];
        const uint32_t bit = 1u << rb.group;
        if (!g || !(pass->dirty_groups & bit)) continue;
        if (!(transitioned & bit)) {
            for (const auto &binding : g->views)
                transition_view(pass->enc, binding.view, binding.state, binding.view->sampled_plane());
            for (size_t i = 0; i < g->buffers.size(); ++i)
                sgl_d3d_transition(pass->enc, g->buffers[i], g->buf_states[i]);
            transitioned |= bit;
        }
        if (rb.kind == 1 && g->csu_base != UINT32_MAX) {
            D3D12_GPU_DESCRIPTOR_HANDLE h = d->csu_heap.gpu(g->csu_base);
            if (pass->is_compute) list->SetComputeRootDescriptorTable(rb.root_param, h);
            else list->SetGraphicsRootDescriptorTable(rb.root_param, h);
        } else if (rb.kind == 2 && g->smp_base != UINT32_MAX) {
            D3D12_GPU_DESCRIPTOR_HANDLE h = d->smp_heap.gpu(g->smp_base);
            if (pass->is_compute) list->SetComputeRootDescriptorTable(rb.root_param, h);
            else list->SetGraphicsRootDescriptorTable(rb.root_param, h);
        } else if (rb.kind == 3 && rb.dyn_index < g->dyn_count) {
            uint32_t off = rb.dyn_index < pass->dyn_counts[rb.group] ? pass->dyn_offsets[rb.group][rb.dyn_index] : 0;
            D3D12_GPU_VIRTUAL_ADDRESS va = g->dyn_addrs[rb.dyn_index] + off;
            if (pass->is_compute) list->SetComputeRootConstantBufferView(rb.root_param, va);
            else list->SetGraphicsRootConstantBufferView(rb.root_param, va);
        }
    }
    pass->dirty_groups = 0;
}

extern "C" void sgl_vertex_ex(uint64_t p, uint32_t slot, uint64_t buf_h, uint64_t offset, uint64_t size) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *b = d3d_obj<SglD3dBuffer>(buf_h);
    if (!pass || !pass->active || pass->is_compute || !b || slot >= MAX_SLOTS) return;
    sgl_d3d_transition(pass->enc, b, D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
    pass->vertices[slot] = {b->gpu_addr + offset, static_cast<UINT>(size ? size : b->size - offset), 0};
    bind_vertex_stream(pass, slot);
    sgl_d3d_encoder_ref(pass->enc, b);
}

extern "C" void sgl_vertex(uint64_t p, uint32_t slot, uint64_t buf_h) { sgl_vertex_ex(p, slot, buf_h, 0, 0); }

extern "C" void sgl_index_ex(uint64_t p, uint64_t buf_h, uint64_t offset, uint64_t size, uint32_t u32_indices) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *b = d3d_obj<SglD3dBuffer>(buf_h);
    if (!pass || !pass->active || pass->is_compute || !b) return;
    sgl_d3d_transition(pass->enc, b, D3D12_RESOURCE_STATE_INDEX_BUFFER);
    D3D12_INDEX_BUFFER_VIEW ibv{};
    ibv.BufferLocation = b->gpu_addr + offset;
    ibv.SizeInBytes = static_cast<UINT>(size ? size : (b->size - offset));
    ibv.Format = u32_indices ? DXGI_FORMAT_R32_UINT : DXGI_FORMAT_R16_UINT;
    pass->enc->list->IASetIndexBuffer(&ibv);
    sgl_d3d_encoder_ref(pass->enc, b);
}

extern "C" void sgl_index(uint64_t p, uint64_t buf_h) { sgl_index_ex(p, buf_h, 0, 0, 1); }

static void draw_offsets(SglD3dPass *pass, uint32_t vertex, uint32_t instance) {
    if (!pass->rpipe->draw_with_offsets) return;
    const uint32_t offsets[] = {vertex, instance};
    pass->enc->list->SetGraphicsRoot32BitConstants(0, 2, offsets, 0);
}

extern "C" void sgl_draw_vertices(uint64_t p, uint32_t first, uint32_t count) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe) return;
    flush_groups(pass);
    draw_offsets(pass, first, 0);
    pass->enc->list->DrawInstanced(count, 1, first, 0);
}

extern "C" void sgl_draw(uint64_t p, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first_instance) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe) return;
    flush_groups(pass);
    draw_offsets(pass, 0, first_instance);
    if (indexed) pass->enc->list->DrawIndexedInstanced(count, instances, 0, 0, first_instance);
    else pass->enc->list->DrawInstanced(count, instances, 0, first_instance);
}

extern "C" void sgl_draw_indexed(uint64_t p, uint32_t count, uint32_t instances, uint32_t first_index,
                                 int32_t base_vertex, uint32_t first_instance) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe) return;
    flush_groups(pass);
    draw_offsets(pass, static_cast<uint32_t>(base_vertex), first_instance);
    pass->enc->list->DrawIndexedInstanced(count, instances, first_index, base_vertex, first_instance);
}

static void execute_indirect(SglD3dEncoder *enc, SglD3dBuffer *args, uint64_t offset, uint32_t count,
                             ID3D12CommandSignature *plain, ID3D12CommandSignature *with_builtins,
                             UINT command_bytes, UINT builtin_words) {
    if ((offset & 3) || offset > args->size || count > (args->size - offset) / command_bytes) {
        sgl_d3d_fail(enc->dev, "invalid indirect command range");
        return;
    }
    sgl_d3d_encoder_ref(enc, args);
    // The argument buffer can also supply shader data or vertex/index input
    // for this command. Preserve those reads, never a previous write state.
    const auto reads = args->first.owner == enc
        ? args->first.pending & D3D12_RESOURCE_STATE_GENERIC_READ : D3D12_RESOURCE_STATE_COMMON;
    const auto use = with_builtins ? D3D12_RESOURCE_STATE_COPY_SOURCE : D3D12_RESOURCE_STATE_INDIRECT_ARGUMENT;
    sgl_d3d_transition(enc, args, reads | use);
    if (!with_builtins) {
        enc->list->ExecuteIndirect(plain, count, args->res, offset, nullptr, 0);
        return;
    }

    // SM 6.6 cannot read draw offsets or dispatch dimensions. ExecuteIndirect
    // consumes root constants *before* each command. Copy the final two draw
    // words (or all three grid words) as the prefix without reading back to CPU.
    auto *&scratch = enc->dev->indirect_scratch;
    if (!scratch) {
        scratch = d3d_obj<SglD3dBuffer>(sgl_buffer(d3d_handle(enc->dev), 65536, 256u | 8u));
        if (!scratch) return;
    }
    const UINT prefix = builtin_words * sizeof(uint32_t);
    const UINT stride = prefix + command_bytes;
    while (count) {
        const UINT batch = std::min(count, static_cast<UINT>(scratch->size / stride));
        // The single queue serializes this private buffer. Every batch ends in
        // INDIRECT_ARGUMENT, a valid before-state also when the buffer is COMMON
        // (creation or decay). No pending encoder needs to own it.
        scratch->barrier(enc->list, 0, D3D12_RESOURCE_STATE_INDIRECT_ARGUMENT, D3D12_RESOURCE_STATE_COPY_DEST);
        for (UINT i = 0; i < batch; ++i) {
            enc->list->CopyBufferRegion(scratch->res, i * stride, args->res, offset + command_bytes - prefix, prefix);
            enc->list->CopyBufferRegion(scratch->res, i * stride + prefix, args->res, offset, command_bytes);
            offset += command_bytes;
        }
        scratch->barrier(enc->list, 0, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_INDIRECT_ARGUMENT);
        enc->list->ExecuteIndirect(with_builtins, batch, scratch->res, 0, nullptr, 0);
        count -= batch;
    }
}

extern "C" void sgl_multi_draw_indirect(uint64_t p, uint64_t buf_h, uint64_t offset, uint32_t count) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *b = d3d_obj<SglD3dBuffer>(buf_h);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe || !b || !count) return;
    flush_groups(pass);
    execute_indirect(pass->enc, b, offset, count, pass->enc->dev->draw_sig,
                     pass->rpipe->draw_with_offsets, sizeof(D3D12_DRAW_ARGUMENTS), 2);
}

extern "C" void sgl_multi_draw_indexed_indirect(uint64_t p, uint64_t buf_h, uint64_t offset, uint32_t count) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *b = d3d_obj<SglD3dBuffer>(buf_h);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe || !b || !count) return;
    flush_groups(pass);
    execute_indirect(pass->enc, b, offset, count, pass->enc->dev->draw_indexed_sig,
                     pass->rpipe->indexed_with_offsets, sizeof(D3D12_DRAW_INDEXED_ARGUMENTS), 2);
}

extern "C" void sgl_draw_indirect(uint64_t p, uint64_t b, uint64_t o) { sgl_multi_draw_indirect(p, b, o, 1); }
extern "C" void sgl_draw_indexed_indirect(uint64_t p, uint64_t b, uint64_t o) { sgl_multi_draw_indexed_indirect(p, b, o, 1); }

extern "C" void sgl_end(uint64_t p) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || pass->is_compute) return;
    for (uint32_t i = 0; i < pass->resolve_count; ++i) {
        auto *src = pass->resolve_src[i];
        auto *dst = pass->resolve_dst[i];
        transition_view(pass->enc, src, D3D12_RESOURCE_STATE_RESOLVE_SOURCE);
        transition_view(pass->enc, dst, D3D12_RESOURCE_STATE_RESOLVE_DEST);
        for (uint32_t layer = 0; layer < src->layers; ++layer) {
            uint32_t si = src->texture->index(src->base_mip, src->base_layer + layer);
            uint32_t di = dst->texture->index(dst->base_mip, dst->base_layer + layer);
            pass->enc->list->ResolveSubresource(dst->texture->res, di, src->texture->res, si, dst->dxgi_format);
        }
    }
    record_timestamp(pass->enc->list, pass->timing, pass->timing_end);
    pass->active = false;
}

extern "C" uint64_t sgl_begin_compute(uint64_t enc_h, uint64_t query, uint32_t start, uint32_t end) {
    auto *enc = d3d_obj<SglD3dEncoder>(enc_h);
    if (!enc || enc->pass.active) return 0;
    enc->pass = {};
    enc->pass.enc = enc;
    enc->pass.is_compute = true;
    enc->pass.active = true;
    enc->pass.timing = d3d_obj<SglD3dTimingSlot>(query);
    enc->pass.timing_end = end;
    record_timestamp(enc->list, enc->pass.timing, start);
    return d3d_handle(&enc->pass);
}

extern "C" void sgl_set_compute_pipeline(uint64_t p, uint64_t pipe_h) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *cp = d3d_obj<SglD3dComputePipeline>(pipe_h);
    if (!pass || !pass->active || !pass->is_compute || !cp) return;
    pass->cpipe = cp;
    pass->dirty_groups = 0xfu;
    pass->enc->list->SetComputeRootSignature(cp->root_sig);
    pass->enc->list->SetPipelineState(cp->pso);
    sgl_d3d_encoder_ref(pass->enc, cp);
}

extern "C" void sgl_set_compute_group(uint64_t p, uint32_t slot, uint64_t g) { sgl_set_group_dynamic(p, slot, g, nullptr, 0); }
extern "C" void sgl_set_compute_group_dynamic(uint64_t p, uint32_t slot, uint64_t g, const uint32_t *o, size_t c) {
    sgl_set_group_dynamic(p, slot, g, o, c);
}

extern "C" void sgl_dispatch(uint64_t p, uint32_t x, uint32_t y, uint32_t z) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || !pass->is_compute || !pass->cpipe) return;
    flush_groups(pass);
    if (pass->cpipe->dispatch_with_grid) {
        const uint32_t grid[] = {x, y, z};
        pass->enc->list->SetComputeRoot32BitConstants(0, 3, grid, 0);
    }
    pass->enc->list->Dispatch(x, y, z);
    sgl_d3d_uav_barrier(pass->enc->list);
}

extern "C" void sgl_dispatch_indirect(uint64_t p, uint64_t buf_h, uint64_t offset) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    auto *b = d3d_obj<SglD3dBuffer>(buf_h);
    if (!pass || !pass->active || !pass->is_compute || !pass->cpipe || !b) return;
    flush_groups(pass);
    execute_indirect(pass->enc, b, offset, 1, pass->enc->dev->dispatch_sig,
                     pass->cpipe->dispatch_with_grid, sizeof(D3D12_DISPATCH_ARGUMENTS), 3);
    sgl_d3d_uav_barrier(pass->enc->list);
}

extern "C" void sgl_end_compute(uint64_t p) {
    auto *pass = d3d_obj<SglD3dPass>(p);
    if (!pass || !pass->active || !pass->is_compute) return;
    record_timestamp(pass->enc->list, pass->timing, pass->timing_end);
    pass->active = false;
}
