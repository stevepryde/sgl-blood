// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct3D 12 resources: limits, buffers, staging uploads, textures, views, samplers, layouts, groups.
#include "d3d12_internal.h"

struct D3dFmtInfo {
    DXGI_FORMAT fmt;
    DXGI_FORMAT typeless;
    DXGI_FORMAT srv_depth;
    uint8_t bytes;
};

static const D3dFmtInfo kFormats[29] = {
    {DXGI_FORMAT_UNKNOWN, DXGI_FORMAT_UNKNOWN, DXGI_FORMAT_UNKNOWN, 0},
    {DXGI_FORMAT_R8G8B8A8_UNORM, DXGI_FORMAT_R8G8B8A8_TYPELESS, DXGI_FORMAT_R8G8B8A8_UNORM, 4},
    {DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, DXGI_FORMAT_R8G8B8A8_TYPELESS, DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, 4},
    {DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_FORMAT_B8G8R8A8_TYPELESS, DXGI_FORMAT_B8G8R8A8_UNORM, 4},
    {DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, DXGI_FORMAT_B8G8R8A8_TYPELESS, DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, 4},
    {DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_R16G16B16A16_FLOAT, 8},
    {DXGI_FORMAT_D32_FLOAT, DXGI_FORMAT_R32_TYPELESS, DXGI_FORMAT_R32_FLOAT, 4},
    {DXGI_FORMAT_R8_UNORM, DXGI_FORMAT_R8_UNORM, DXGI_FORMAT_R8_UNORM, 1},
    {DXGI_FORMAT_R8G8_UINT, DXGI_FORMAT_R8G8_UINT, DXGI_FORMAT_R8G8_UINT, 2},
    {DXGI_FORMAT_R16_FLOAT, DXGI_FORMAT_R16_FLOAT, DXGI_FORMAT_R16_FLOAT, 2},
    {DXGI_FORMAT_R32_FLOAT, DXGI_FORMAT_R32_FLOAT, DXGI_FORMAT_R32_FLOAT, 4},
    {DXGI_FORMAT_R16G16_FLOAT, DXGI_FORMAT_R16G16_FLOAT, DXGI_FORMAT_R16G16_FLOAT, 4},
    {DXGI_FORMAT_R32G32_FLOAT, DXGI_FORMAT_R32G32_FLOAT, DXGI_FORMAT_R32G32_FLOAT, 8},
    {DXGI_FORMAT_R32G32B32A32_FLOAT, DXGI_FORMAT_R32G32B32A32_FLOAT, DXGI_FORMAT_R32G32B32A32_FLOAT, 16},
    {DXGI_FORMAT_R32_UINT, DXGI_FORMAT_R32_UINT, DXGI_FORMAT_R32_UINT, 4},
    {DXGI_FORMAT_R8G8_UNORM, DXGI_FORMAT_R8G8_UNORM, DXGI_FORMAT_R8G8_UNORM, 2},
    {DXGI_FORMAT_R16_UINT, DXGI_FORMAT_R16_UINT, DXGI_FORMAT_R16_UINT, 2},
    {DXGI_FORMAT_R8_UINT, DXGI_FORMAT_R8_UINT, DXGI_FORMAT_R8_UINT, 1},
    {DXGI_FORMAT_R11G11B10_FLOAT, DXGI_FORMAT_R11G11B10_FLOAT, DXGI_FORMAT_R11G11B10_FLOAT, 4},
    {DXGI_FORMAT_R10G10B10A2_UNORM, DXGI_FORMAT_R10G10B10A2_UNORM, DXGI_FORMAT_R10G10B10A2_UNORM, 4},
    {DXGI_FORMAT_R32G32_UINT, DXGI_FORMAT_R32G32_UINT, DXGI_FORMAT_R32G32_UINT, 8},
    {DXGI_FORMAT_R32G32B32A32_UINT, DXGI_FORMAT_R32G32B32A32_UINT, DXGI_FORMAT_R32G32B32A32_UINT, 16},
    {DXGI_FORMAT_D24_UNORM_S8_UINT, DXGI_FORMAT_R24G8_TYPELESS, DXGI_FORMAT_X24_TYPELESS_G8_UINT, 4},
    {DXGI_FORMAT_D32_FLOAT_S8X24_UINT, DXGI_FORMAT_R32G8X24_TYPELESS, DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS, 8},
    {DXGI_FORMAT_BC7_UNORM, DXGI_FORMAT_BC7_TYPELESS, DXGI_FORMAT_BC7_UNORM, 16},
    {DXGI_FORMAT_BC7_UNORM_SRGB, DXGI_FORMAT_BC7_TYPELESS, DXGI_FORMAT_BC7_UNORM_SRGB, 16},
    {DXGI_FORMAT_BC6H_UF16, DXGI_FORMAT_BC6H_UF16, DXGI_FORMAT_BC6H_UF16, 16},
    {DXGI_FORMAT_UNKNOWN, DXGI_FORMAT_UNKNOWN, DXGI_FORMAT_UNKNOWN, 16}, // ETC2 unsupported on D3D12
    {DXGI_FORMAT_UNKNOWN, DXGI_FORMAT_UNKNOWN, DXGI_FORMAT_UNKNOWN, 16}, // ASTC unsupported on D3D12
};

DXGI_FORMAT sgl_d3d_format(uint32_t code) { return code <= 28 ? kFormats[code].fmt : DXGI_FORMAT_UNKNOWN; }
DXGI_FORMAT sgl_d3d_typeless_format(uint32_t code) { return code <= 28 ? kFormats[code].typeless : DXGI_FORMAT_UNKNOWN; }
uint32_t sgl_d3d_format_bytes(uint32_t code) { return code <= 28 ? kFormats[code].bytes : 0; }

DXGI_FORMAT sgl_d3d_srv_format(uint32_t code, uint32_t aspect) {
    if (code == 23 && aspect == 2) return DXGI_FORMAT_X32_TYPELESS_G8X24_UINT;
    return code <= 28 ? kFormats[code].srv_depth : DXGI_FORMAT_UNKNOWN;
}

D3D12_COMPARISON_FUNC sgl_d3d_compare(uint32_t code) {
    switch (code) {
        case 1: return D3D12_COMPARISON_FUNC_LESS_EQUAL;
        case 2: return D3D12_COMPARISON_FUNC_GREATER_EQUAL;
        case 3: return D3D12_COMPARISON_FUNC_GREATER;
        case 4: return D3D12_COMPARISON_FUNC_LESS;
        case 5: return D3D12_COMPARISON_FUNC_ALWAYS;
        case 6: return D3D12_COMPARISON_FUNC_EQUAL;
        default: return D3D12_COMPARISON_FUNC_NEVER;
    }
}

extern "C" uint64_t sgl_limit(uint64_t device, uint32_t which) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d) return 0;
    switch (which) {
        case 0: return 16384;
        case 1: return 2ULL * 1024 * 1024 * 1024;
        case 2: return 2ULL * 1024 * 1024 * 1024;
        case 3: return 1;
        case 4: return 64;
        case 5: return 1;
        case 6: return 128;
        case 7: return D3D_MAX_GROUPS;
        case 8: return 65535;
        case 9: return d->has_f16 ? 1 : 0;
        case 10: return 1; // BC1-BC7 mandatory on D3D12
        case 11: return 0; // ETC2
        case 12: return 0; // ASTC
        case 13: return 2048;
        case 14: return 2048;
        case 15: return 128;
        case 16: return 1;
        case 24: return d->has_subgroups ? 1 : 0;
        case 25: return 1; // ExecuteIndirect multi-draw
        case 26: return 256;
        case 27: return 0; // MetalFX
        case 28: return d->has_rg11b10_render ? 1 : 0;
        case 29: return 1; // Disk DXIL cache
        case 30: return 3; // Native HLSL SM 6.6 (//sgl:hlsl -> DXIL)
        default: return sgl_d3d_rt_limits(d, which);
    }
}

static void destroy_buffer(void *p) {
    auto *b = static_cast<SglD3dBuffer *>(p);
    if (b->res && b->mapped) b->res->Unmap(0, nullptr);
    com_release(b->res);
}

extern "C" uint64_t sgl_buffer(uint64_t device, uint64_t size, uint32_t usage) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d || !size) return 0;
    // Align uniform buffers up to 256 bytes for D3D12 CBV requirements.
    uint64_t alloc_size = (usage & 64u) ? ((size + 255ULL) & ~255ULL) : ((size + 3ULL) & ~3ULL);
    bool is_readback = (usage & 1u) != 0;
    bool is_upload = (usage & 2u) != 0 && !is_readback;

    D3D12_HEAP_PROPERTIES hp{};
    hp.Type = is_readback ? D3D12_HEAP_TYPE_READBACK
            : is_upload   ? D3D12_HEAP_TYPE_UPLOAD
                          : D3D12_HEAP_TYPE_DEFAULT;
    D3D12_RESOURCE_STATES init_state = is_readback ? D3D12_RESOURCE_STATE_COPY_DEST
                                     : is_upload   ? D3D12_RESOURCE_STATE_GENERIC_READ
                                                   : D3D12_RESOURCE_STATE_COMMON;
    D3D12_RESOURCE_FLAGS rflags = (!is_readback && !is_upload && (usage & 128u))
                                ? D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS
                                : D3D12_RESOURCE_FLAG_NONE;

    D3D12_RESOURCE_DESC rd{};
    rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    rd.Width = alloc_size;
    rd.Height = 1;
    rd.DepthOrArraySize = 1;
    rd.MipLevels = 1;
    rd.SampleDesc.Count = 1;
    rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    rd.Flags = rflags;

    auto *b = new SglD3dBuffer();
    sgl_d3d_obj_init(b, 1, d, destroy_buffer);
    b->size = size;
    b->usage = usage;
    b->first.committed = init_state;
    if (FAILED(d->device->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd, init_state,
                                                  nullptr, IID_PPV_ARGS(&b->res)))) {
        delete b;
        return sgl_d3d_fail(d, "buffer creation failed");
    }
    b->gpu_addr = b->res->GetGPUVirtualAddress();
    if (is_readback || is_upload) {
        D3D12_RANGE empty{0, 0};
        if (FAILED(b->res->Map(0, is_upload ? &empty : nullptr, &b->mapped))) {
            destroy_buffer(b);
            delete b;
            return sgl_d3d_fail(d, "buffer map failed");
        }
    }
    return d3d_handle(b);
}

static uint8_t *stage_upload(SglD3dQueue *q, uint64_t bytes, uint64_t align,
                             ID3D12Resource **out_res, uint64_t *out_off) {
    SglD3dDevice *d = q->dev;
    if (!q->upload_list) {
        if (FAILED(d->device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&q->upload_alloc))) ||
            FAILED(d->device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, q->upload_alloc, nullptr,
                                                IID_PPV_ARGS(&q->upload_list)))) {
            com_release(q->upload_list);
            com_release(q->upload_alloc);
            sgl_d3d_fail(d, "upload command list creation failed");
            return nullptr;
        }
    }
    uint64_t done = q->fence->GetCompletedValue();
    SglD3dUploadPage *p = q->current_page;
    uint64_t aligned_used = p ? ((p->used + align - 1) & ~(align - 1)) : 0;
    if (!p || bytes > p->capacity - aligned_used) {
        p = nullptr;
        for (SglD3dUploadPage *c : q->pages) {
            if (c->owner_fence != UINT64_MAX && c->owner_fence <= done && c->capacity >= bytes) {
                p = c;
                break;
            }
        }
        if (!p) {
            uint64_t cap = (bytes + 511ULL) & ~511ULL;
            if (cap < 1024 * 1024) cap = 1024 * 1024;
            p = new SglD3dUploadPage();
            D3D12_HEAP_PROPERTIES hp{};
            hp.Type = D3D12_HEAP_TYPE_UPLOAD;
            D3D12_RESOURCE_DESC rd{};
            rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
            rd.Width = cap;
            rd.Height = 1;
            rd.DepthOrArraySize = 1;
            rd.MipLevels = 1;
            rd.SampleDesc.Count = 1;
            rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
            D3D12_RANGE empty{0, 0};
            if (FAILED(d->device->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
                                                          D3D12_RESOURCE_STATE_GENERIC_READ, nullptr,
                                                          IID_PPV_ARGS(&p->res))) ||
                FAILED(p->res->Map(0, &empty, reinterpret_cast<void **>(&p->mapped)))) {
                com_release(p->res);
                delete p;
                sgl_d3d_fail(d, "upload page alloc failed");
                return nullptr;
            }
            p->capacity = cap;
            q->pages.push_back(p);
        }
        p->used = 0;
        p->owner_fence = UINT64_MAX;
        q->current_page = p;
        aligned_used = 0;
    }
    *out_res = p->res;
    *out_off = aligned_used;
    uint8_t *ptr = p->mapped + aligned_used;
    p->used = aligned_used + ((bytes + 255ULL) & ~255ULL);
    return ptr;
}

extern "C" void sgl_write_offset(uint64_t queue, uint64_t buffer, uint64_t offset, const uint8_t *data, size_t len) {
    auto *q = d3d_obj<SglD3dQueue>(queue);
    auto *dst = d3d_obj<SglD3dBuffer>(buffer);
    if (!q || !dst || !data || !len || offset > dst->size || len > dst->size - offset) return;
    ID3D12Resource *src = nullptr;
    uint64_t src_off = 0;
    uint8_t *ptr = stage_upload(q, len, 256, &src, &src_off);
    if (!ptr) return;
    std::memcpy(ptr, data, len);
    if (!(dst->usage & 3u)) dst->begin_upload(q->upload_list);
    q->upload_list->CopyBufferRegion(dst->res, offset, src, src_off, len);
    if (!(dst->usage & 3u)) dst->finish_upload(q->upload_list);
    sgl_d3d_retain(dst);
    q->upload_refs.push_back(dst);
}

extern "C" void sgl_write(uint64_t q, uint64_t b, const uint8_t *d, size_t len) { sgl_write_offset(q, b, 0, d, len); }
extern "C" void sgl_rows(uint64_t q, uint64_t b, const float (*d)[4], size_t rows) {
    if (rows <= SIZE_MAX / sizeof(*d)) sgl_write(q, b, reinterpret_cast<const uint8_t *>(d), rows * sizeof(*d));
}

static void destroy_texture(void *p) {
    auto *t = static_cast<SglD3dTexture *>(p);
    if (t->owned) com_release(t->res);
}

static uint64_t create_texture(uint64_t device, uint32_t w, uint32_t h, uint32_t d_or_l,
                               uint32_t mips, uint32_t fmt, uint32_t samples, uint32_t usage, bool is_3d) {
    auto *dev = d3d_obj<SglD3dDevice>(device);
    DXGI_FORMAT df = sgl_d3d_format(fmt);
    if (!dev || !w || !h || !d_or_l || !mips || df == DXGI_FORMAT_UNKNOWN ||
        d_or_l > UINT16_MAX || mips > UINT16_MAX) return 0;
    if (samples != 1 && samples != 4) return 0;
    bool is_depth = (fmt == 6 || fmt == 22 || fmt == 23);

    D3D12_RESOURCE_FLAGS rf = D3D12_RESOURCE_FLAG_NONE;
    if (usage & 8u) rf |= D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    if (usage & 16u) rf |= is_depth ? D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL : D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;

    D3D12_RESOURCE_DESC rd{};
    rd.Dimension = is_3d ? D3D12_RESOURCE_DIMENSION_TEXTURE3D : D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    rd.Width = w;
    rd.Height = h;
    rd.DepthOrArraySize = static_cast<UINT16>(d_or_l);
    rd.MipLevels = static_cast<UINT16>(mips);
    rd.Format = (is_depth || fmt == 1 || fmt == 2 || fmt == 3 || fmt == 4 || fmt == 24 || fmt == 25)
                ? sgl_d3d_typeless_format(fmt) : df;
    rd.SampleDesc.Count = samples;
    rd.Flags = rf;

    D3D12_HEAP_PROPERTIES hp{};
    hp.Type = D3D12_HEAP_TYPE_DEFAULT;
    auto *t = new SglD3dTexture();
    sgl_d3d_obj_init(t, 4, dev, destroy_texture);
    t->width = w;
    t->height = h;
    t->depth = is_3d ? d_or_l : 1;
    t->layers = is_3d ? 1 : d_or_l;
    t->mips = mips;
    t->format = fmt;
    t->samples = samples;
    t->usage = usage;
    t->dxgi_format = rd.Format;
    t->rtv_format = df;
    t->srv_format = sgl_d3d_srv_format(fmt, 0);
    t->is_3d = is_3d;
    t->is_depth = is_depth;
    t->owned = true;

    if (FAILED(dev->device->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
                                                    D3D12_RESOURCE_STATE_COMMON, nullptr,
                                                    IID_PPV_ARGS(&t->res)))) {
        delete t;
        return sgl_d3d_fail(dev, "texture creation failed");
    }
    t->extra.resize(t->mips * t->layers * (t->has_stencil() ? 2u : 1u) - 1);
    return d3d_handle(t);
}

extern "C" uint64_t sgl_texture(uint64_t d, uint32_t w, uint32_t h, uint32_t l, uint32_t f, uint32_t s, uint32_t u) {
    return create_texture(d, w, h, l, 1, f, s, u, false);
}
extern "C" uint64_t sgl_texture_ex(uint64_t d, uint32_t w, uint32_t h, uint32_t l, uint32_t m, uint32_t f, uint32_t s, uint32_t u) {
    return create_texture(d, w, h, l, m, f, s, u, false);
}
extern "C" uint64_t sgl_texture_3d(uint64_t d, uint32_t w, uint32_t h, uint32_t dp, uint32_t m, uint32_t f, uint32_t u) {
    return create_texture(d, w, h, dp, m, f, 1, u, true);
}

extern "C" void sgl_write_texture_3d(uint64_t queue, uint64_t texture, uint32_t x, uint32_t y, uint32_t z, uint32_t mip,
                                     uint32_t w, uint32_t h, uint32_t d, uint32_t pitch, uint32_t rows,
                                     const uint8_t *data, size_t len) {
    auto *q = d3d_obj<SglD3dQueue>(queue);
    auto *t = d3d_obj<SglD3dTexture>(texture);
    if (!q || !t || !data || !t->contains(mip, z, d) || t->is_depth) return;
    if (!valid_upload(t->format, w, h, d, pitch, rows, len)) return;

    uint32_t block = t->format >= 24 ? 4u : 1u;
    uint32_t bpp = sgl_d3d_format_bytes(t->format);
    uint32_t row_blocks = (w + block - 1) / block;
    uint32_t col_blocks = (h + block - 1) / block;
    uint32_t tight_row = row_blocks * bpp;
    uint32_t d3d_pitch = (tight_row + D3D12_TEXTURE_DATA_PITCH_ALIGNMENT - 1) & ~(D3D12_TEXTURE_DATA_PITCH_ALIGNMENT - 1);
    uint64_t slice_bytes = static_cast<uint64_t>(d3d_pitch) * col_blocks;
    // Array layers use separate placed footprints. Volume slices share one.
    if (!t->is_3d && d > 1) {
        constexpr uint64_t align = D3D12_TEXTURE_DATA_PLACEMENT_ALIGNMENT;
        slice_bytes = (slice_bytes + align - 1) & ~(align - 1);
    }
    uint64_t total_bytes = slice_bytes * d;

    ID3D12Resource *src = nullptr;
    uint64_t src_off = 0;
    uint8_t *dst_ptr = stage_upload(q, total_bytes, D3D12_TEXTURE_DATA_PLACEMENT_ALIGNMENT, &src, &src_off);
    if (!dst_ptr) return;

    uint32_t src_rows = rows ? rows : col_blocks;
    for (uint32_t zi = 0; zi < d; ++zi) {
        const uint8_t *ss = data + static_cast<size_t>(zi) * src_rows * pitch;
        uint8_t *ds = dst_ptr + static_cast<size_t>(zi) * slice_bytes;
        for (uint32_t r = 0; r < col_blocks; ++r)
            std::memcpy(ds + static_cast<size_t>(r) * d3d_pitch, ss + static_cast<size_t>(r) * pitch, tight_row);
    }

    uint32_t slices = t->is_3d ? 1u : d;
    for (uint32_t s = 0; s < slices; ++s) {
        D3D12_TEXTURE_COPY_LOCATION src_loc{};
        src_loc.pResource = src;
        src_loc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        src_loc.PlacedFootprint.Offset = src_off + static_cast<uint64_t>(s) * slice_bytes;
        src_loc.PlacedFootprint.Footprint.Format = t->rtv_format;
        src_loc.PlacedFootprint.Footprint.Width = row_blocks * block;
        src_loc.PlacedFootprint.Footprint.Height = col_blocks * block;
        src_loc.PlacedFootprint.Footprint.Depth = t->is_3d ? d : 1u;
        src_loc.PlacedFootprint.Footprint.RowPitch = d3d_pitch;

        D3D12_TEXTURE_COPY_LOCATION dst_loc{};
        dst_loc.pResource = t->res;
        dst_loc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        dst_loc.SubresourceIndex = t->index(mip, z + s);

        t->begin_upload(q->upload_list, dst_loc.SubresourceIndex);
        q->upload_list->CopyTextureRegion(&dst_loc, x, y, t->is_3d ? z : 0, &src_loc, nullptr);
        t->finish_upload(q->upload_list, dst_loc.SubresourceIndex);
    }
    sgl_d3d_retain(t);
    q->upload_refs.push_back(t);
}

extern "C" void sgl_write_texture(uint64_t q, uint64_t tex, uint32_t x, uint32_t y, uint32_t layer,
                                  uint32_t w, uint32_t h, uint32_t pitch, const uint8_t *data, size_t len) {
    sgl_write_texture_3d(q, tex, x, y, layer, 0, w, h, 1, pitch, h, data, len);
}

static void destroy_view(void *p) {
    auto *v = static_cast<SglD3dView *>(p);
    v->dev->rtv_heap.free_range(v->rtv_idx);
    for (uint32_t idx : v->dsv_idx) v->dev->dsv_heap.free_range(idx);
    if (v->texture) sgl_d3d_release(v->texture);
}

uint32_t sgl_d3d_view_rtv(SglD3dView *v) {
    if (v->rtv_idx != UINT32_MAX) return v->rtv_idx;
    v->rtv_idx = v->dev->rtv_heap.alloc_range(1);
    if (v->rtv_idx == UINT32_MAX) return UINT32_MAX;
    D3D12_RENDER_TARGET_VIEW_DESC d{};
    d.Format = v->dxgi_format;
    if (v->texture->samples > 1 && v->texture->layers > 1) {
        d.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2DMSARRAY;
        d.Texture2DMSArray.FirstArraySlice = v->base_layer;
        d.Texture2DMSArray.ArraySize = v->layers;
    } else if (v->texture->samples > 1) {
        d.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2DMS;
    } else if (v->texture->is_3d) {
        d.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE3D;
        d.Texture3D.MipSlice = v->base_mip;
        d.Texture3D.FirstWSlice = v->base_layer;
        d.Texture3D.WSize = v->layers;
    } else if (v->texture->layers > 1) {
        d.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2DARRAY;
        d.Texture2DArray.MipSlice = v->base_mip;
        d.Texture2DArray.FirstArraySlice = v->base_layer;
        d.Texture2DArray.ArraySize = v->layers;
    } else {
        d.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D;
        d.Texture2D.MipSlice = v->base_mip;
    }
    v->dev->device->CreateRenderTargetView(v->texture->res, &d, v->dev->rtv_heap.cpu(v->rtv_idx));
    return v->rtv_idx;
}

uint32_t sgl_d3d_view_dsv(SglD3dView *v, D3D12_DSV_FLAGS flags) {
    auto &idx = v->dsv_idx[flags];
    if (idx != UINT32_MAX) return idx;
    idx = v->dev->dsv_heap.alloc_range(1);
    if (idx == UINT32_MAX) return UINT32_MAX;
    D3D12_DEPTH_STENCIL_VIEW_DESC d{};
    d.Format = v->dxgi_format;
    d.Flags = flags;
    if (v->texture->samples > 1 && v->texture->layers > 1) {
        d.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2DMSARRAY;
        d.Texture2DMSArray.FirstArraySlice = v->base_layer;
        d.Texture2DMSArray.ArraySize = v->layers;
    } else if (v->texture->samples > 1) {
        d.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2DMS;
    } else if (v->texture->layers > 1) {
        d.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2DARRAY;
        d.Texture2DArray.MipSlice = v->base_mip;
        d.Texture2DArray.FirstArraySlice = v->base_layer;
        d.Texture2DArray.ArraySize = v->layers;
    } else {
        d.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2D;
        d.Texture2D.MipSlice = v->base_mip;
    }
    v->dev->device->CreateDepthStencilView(v->texture->res, &d, v->dev->dsv_heap.cpu(idx));
    return idx;
}

void sgl_d3d_create_view_srv(SglD3dDevice *dev, SglD3dView *v, D3D12_CPU_DESCRIPTOR_HANDLE dst) {
    D3D12_SHADER_RESOURCE_VIEW_DESC d{};
    d.Format = sgl_d3d_srv_format(v->format, v->aspect);
    // Both DXGI stencil SRV formats expose stencil in G. WebGPU reads it in R.
    d.Shader4ComponentMapping = v->sampled_plane()
        ? D3D12_ENCODE_SHADER_4_COMPONENT_MAPPING(D3D12_SHADER_COMPONENT_MAPPING_FROM_MEMORY_COMPONENT_1,
                                                   D3D12_SHADER_COMPONENT_MAPPING_FORCE_VALUE_0,
                                                   D3D12_SHADER_COMPONENT_MAPPING_FORCE_VALUE_0,
                                                   D3D12_SHADER_COMPONENT_MAPPING_FORCE_VALUE_1)
        : D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    if (v->texture->samples > 1 && v->texture->layers > 1) {
        d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2DMSARRAY;
        d.Texture2DMSArray.FirstArraySlice = v->base_layer;
        d.Texture2DMSArray.ArraySize = v->layers;
    } else if (v->texture->samples > 1) {
        d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2DMS;
    } else if (v->dim == 5) {
        d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE3D;
        d.Texture3D.MostDetailedMip = v->base_mip;
        d.Texture3D.MipLevels = v->mips;
    } else if (v->dim == 4 || (v->dim == 3 && v->base_layer)) {
        d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURECUBEARRAY;
        d.TextureCubeArray.MostDetailedMip = v->base_mip;
        d.TextureCubeArray.MipLevels = v->mips;
        d.TextureCubeArray.First2DArrayFace = v->base_layer;
        d.TextureCubeArray.NumCubes = v->layers / 6;
    } else if (v->dim == 3) {
        d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURECUBE;
        d.TextureCube.MostDetailedMip = v->base_mip;
        d.TextureCube.MipLevels = v->mips;
    } else if (v->dim == 2 || v->texture->layers > 1) {
        d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2DARRAY;
        d.Texture2DArray.MostDetailedMip = v->base_mip;
        d.Texture2DArray.MipLevels = v->mips;
        d.Texture2DArray.FirstArraySlice = v->base_layer;
        d.Texture2DArray.ArraySize = v->layers;
        d.Texture2DArray.PlaneSlice = v->sampled_plane();
    } else {
        d.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
        d.Texture2D.MostDetailedMip = v->base_mip;
        d.Texture2D.MipLevels = v->mips;
        d.Texture2D.PlaneSlice = v->sampled_plane();
    }
    dev->device->CreateShaderResourceView(v->texture->res, &d, dst);
}

void sgl_d3d_create_view_uav(SglD3dDevice *dev, SglD3dView *v, D3D12_CPU_DESCRIPTOR_HANDLE dst) {
    D3D12_UNORDERED_ACCESS_VIEW_DESC d{};
    d.Format = v->dxgi_format;
    if (v->dim == 5) {
        d.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE3D;
        d.Texture3D.MipSlice = v->base_mip;
        d.Texture3D.FirstWSlice = 0;
        d.Texture3D.WSize = v->texture->depth >> v->base_mip;
        if (!d.Texture3D.WSize) d.Texture3D.WSize = 1;
    } else if (v->dim == 2 || v->texture->layers > 1) {
        d.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE2DARRAY;
        d.Texture2DArray.MipSlice = v->base_mip;
        d.Texture2DArray.FirstArraySlice = v->base_layer;
        d.Texture2DArray.ArraySize = v->layers;
    } else {
        d.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE2D;
        d.Texture2D.MipSlice = v->base_mip;
    }
    dev->device->CreateUnorderedAccessView(v->texture->res, nullptr, &d, dst);
}

extern "C" uint64_t sgl_view_ex(uint64_t texture, uint32_t dim, uint32_t base_layer, uint32_t layers,
                                uint32_t base_mip, uint32_t mips, uint32_t format, uint32_t aspect) {
    auto *t = d3d_obj<SglD3dTexture>(texture);
    if (!t || !valid_view(dim, base_layer, layers, mips, format, aspect)) return 0;
    if (base_mip >= t->mips || mips > t->mips - base_mip ||
        base_layer >= t->layers || layers > t->layers - base_layer) return 0;
    uint32_t eff = format ? format : t->format;
    DXGI_FORMAT df = sgl_d3d_format(eff);
    if (df == DXGI_FORMAT_UNKNOWN) return 0;
    auto *v = new SglD3dView();
    sgl_d3d_obj_init(v, 3, t->dev, destroy_view);
    sgl_d3d_retain(t);
    v->texture = t;
    v->dim = dim;
    v->base_layer = base_layer;
    v->layers = layers;
    v->base_mip = base_mip;
    v->mips = mips;
    v->format = eff;
    v->aspect = aspect;
    v->dxgi_format = df;
    return d3d_handle(v);
}

extern "C" uint64_t sgl_view(uint64_t tex, uint32_t base, uint32_t layers) {
    auto *t = d3d_obj<SglD3dTexture>(tex);
    if (!t) return 0;
    if (layers == 0) return sgl_view_ex(tex, 2, base, 1, 0, t->mips, 0, 0);
    return sgl_view_ex(tex, layers > 1 ? 2 : 1, base, layers, 0, t->mips, 0, 0);
}

extern "C" uint64_t sgl_view_mip(uint64_t tex, uint32_t bl, uint32_t l, uint32_t bm, uint32_t m, uint32_t fmt) {
    return sgl_view_ex(tex, l == 0 ? 2 : (l > 1 ? 2 : 1), bl, l ? l : 1, bm, m, fmt, 0);
}

static void destroy_sampler(void *p) {
    auto *s = static_cast<SglD3dSampler *>(p);
    s->dev->smp_heap.free_range(s->heap_idx);
}

static D3D12_TEXTURE_ADDRESS_MODE d3d_addr(uint32_t a) {
    return a == 1 ? D3D12_TEXTURE_ADDRESS_MODE_WRAP
         : a == 2 ? D3D12_TEXTURE_ADDRESS_MODE_MIRROR
                  : D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
}

static uint64_t create_sampler_full(uint64_t device, uint32_t mag, uint32_t min, uint32_t mip,
                                    float max_lod, uint32_t compare, uint32_t u, uint32_t v, uint32_t w, uint32_t aniso) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d) return 0;
    auto *s = new SglD3dSampler();
    sgl_d3d_obj_init(s, 2, d, destroy_sampler);
    s->is_comparison = compare != 0;
    D3D12_SAMPLER_DESC sd{};
    if (aniso > 1) {
        sd.Filter = compare ? D3D12_FILTER_COMPARISON_ANISOTROPIC : D3D12_FILTER_ANISOTROPIC;
        sd.MaxAnisotropy = aniso > 16 ? 16 : aniso;
    } else {
        D3D12_FILTER_TYPE fmin = min ? D3D12_FILTER_TYPE_LINEAR : D3D12_FILTER_TYPE_POINT;
        D3D12_FILTER_TYPE fmag = mag ? D3D12_FILTER_TYPE_LINEAR : D3D12_FILTER_TYPE_POINT;
        D3D12_FILTER_TYPE fmip = (mip >= 2 || mip == 1) ? D3D12_FILTER_TYPE_LINEAR : D3D12_FILTER_TYPE_POINT;
        sd.Filter = D3D12_ENCODE_BASIC_FILTER(fmin, fmag, fmip,
            compare ? D3D12_FILTER_REDUCTION_TYPE_COMPARISON : D3D12_FILTER_REDUCTION_TYPE_STANDARD);
        sd.MaxAnisotropy = 1;
    }
    sd.AddressU = d3d_addr(u);
    sd.AddressV = d3d_addr(v);
    sd.AddressW = d3d_addr(w);
    sd.ComparisonFunc = compare ? sgl_d3d_compare(compare) : D3D12_COMPARISON_FUNC_NEVER;
    sd.MinLOD = 0.0f;
    sd.MaxLOD = max_lod;
    s->desc = sd;
    s->heap_idx = d->smp_heap.alloc_range(1);
    if (s->heap_idx == UINT32_MAX) {
        delete s;
        return sgl_d3d_fail(d, "sampler heap exhausted");
    }
    d->device->CreateSampler(&sd, d->smp_heap.cpu(s->heap_idx));
    return d3d_handle(s);
}

extern "C" uint64_t sgl_sampler_ex(uint64_t d, uint32_t lin, uint32_t mlin, uint32_t cmp,
                                   uint32_t u, uint32_t v, uint32_t w, uint32_t aniso) {
    if (!valid_sampler(lin, mlin, cmp, u, v, w, aniso)) return 0;
    return create_sampler_full(d, lin, lin, mlin ? 2 : 0, D3D12_FLOAT32_MAX, cmp, u, v, w, aniso);
}

extern "C" uint64_t sgl_sampler_filter(uint64_t d, uint32_t lin, uint32_t cmp, uint32_t rep, uint32_t aniso) {
    return sgl_sampler_ex(d, lin, rep ? 1 : 0, cmp ? 1 : 0, rep ? 1 : 0, rep ? 1 : 0, rep ? 1 : 0, aniso ? aniso : 1);
}

extern "C" uint64_t sgl_sampler(uint64_t d, uint32_t cmp, uint32_t rep, uint32_t aniso) {
    return sgl_sampler_filter(d, 1, cmp, rep, aniso);
}

extern "C" uint64_t sgl_sampler_material(uint64_t d, uint32_t mag, uint32_t min, uint32_t mip, uint32_t u, uint32_t v, uint32_t aniso) {
    if (mag > 1 || min > 1 || mip > 2 || u > 2 || v > 2 || !aniso || aniso > 16) return 0;
    return create_sampler_full(d, mag, min, mip == 2 ? 2 : 0, mip == 0 ? 0.0f : D3D12_FLOAT32_MAX, 0, u, v, 0, aniso);
}

static void destroy_shader(void *p) { std::free(static_cast<SglD3dShader *>(p)->source); }

extern "C" uint64_t sgl_shader(uint64_t device, const uint8_t *source, size_t len) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d || !source || !len) return 0;
    auto *s = new SglD3dShader();
    sgl_d3d_obj_init(s, 5, d, destroy_shader);
    s->source = static_cast<uint8_t *>(std::malloc(len));
    if (!s->source) { delete s; return 0; }
    std::memcpy(s->source, source, len);
    s->length = len;
    if (len >= 4 && !std::memcmp(source, "DXBC", 4)) s->language = SGL_D3D_DXIL;
    else if (len >= 10 && !std::memcmp(source, "//sgl:dxil", 10)) s->language = SGL_D3D_DXIL;
    else if (len >= 10 && !std::memcmp(source, "//sgl:hlsl", 10)) s->language = SGL_D3D_HLSL;
    else if (len >= 11 && !std::memcmp(source, "//sgl:slang", 11)) s->language = SGL_D3D_SLANG;
    else s->language = SGL_D3D_WGSL;
    return d3d_handle(s);
}

extern "C" uint64_t sgl_layout_ex(uint64_t device, const uint32_t *words, size_t n) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    if (!d || !valid_layout(words, n)) return 0;
    auto *l = new SglD3dLayout();
    sgl_d3d_obj_init(l, 6, d, nullptr);
    size_t count = n / 4;
    for (size_t i = 0; i < count; ++i) {
        uint32_t k = words[i * 4 + 2];
        SglD3dEntry &e = l->entries[i];
        e.binding = words[i * 4];
        e.visibility = static_cast<uint8_t>(words[i * 4 + 1]);
        e.kind = static_cast<uint8_t>(k);
        e.format = words[i * 4 + 3];
        e.is_dynamic = (k == 28);
        e.is_cbv = (k == 1 || k == 28);
        e.is_sampler = (k == 3 || k == 4 || k == 9);
        // Naga emits RWTexture (u-register) even for read-only storage textures.
        e.is_uav = k == 8 || storage_kind(k);
        if (e.is_dynamic) l->dynamics++;
    }
    l->count = static_cast<uint32_t>(count);
    return d3d_handle(l);
}

extern "C" uint64_t sgl_layout(uint64_t device, const uint32_t *words, size_t count) {
    if ((!words && count) || count % 3 || count > D3D_MAX_ENTRIES * 3) return 0;
    uint32_t ex[D3D_MAX_ENTRIES * 4];
    size_t n = count / 3;
    for (size_t i = 0; i < n; ++i) {
        ex[i * 4] = words[i * 3];
        ex[i * 4 + 1] = words[i * 3 + 1];
        ex[i * 4 + 2] = words[i * 3 + 2];
        ex[i * 4 + 3] = 0;
    }
    return sgl_layout_ex(device, ex, n * 4);
}

SglD3dGroup::~SglD3dGroup() {
    // Encoders and submitted lists retain the group until drop or retirement.
    dev->csu_heap.free_range(csu_base, csu_count);
    dev->smp_heap.free_range(smp_base, smp_count);
    dev->csu_heap.free_range(smp_idx_srv);
    com_release(smp_idx_buf);
    for (SglD3dObj *o : refs) sgl_d3d_release(o);
    sgl_d3d_release(layout);
}

extern "C" uint64_t sgl_group_ex(uint64_t device, uint64_t layout, const uint64_t *words, size_t n) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    auto *l = d3d_obj<SglD3dLayout>(layout);
    if (!d || !l || l->is_ray_maps || !valid_group(words, n) || n / 5 != l->count) return 0;

    auto *g = new SglD3dGroup();
    sgl_d3d_obj_init(g, 7, d, nullptr);
    sgl_d3d_retain(l);
    g->layout = l;

    uint32_t csu_n = 0, smp_n = 0, max_smp_binding = 0;
    for (uint32_t i = 0; i < l->count; ++i) {
        if (l->entries[i].is_dynamic) continue;
        if (l->entries[i].is_sampler) {
            smp_n++;
            if (l->entries[i].binding + 1 > max_smp_binding) max_smp_binding = l->entries[i].binding + 1;
        } else {
            csu_n++;
        }
    }
    if (csu_n) {
        g->csu_base = d->csu_heap.alloc_range(csu_n);
        g->csu_count = csu_n;
        if (g->csu_base == UINT32_MAX) { sgl_d3d_release(g); return sgl_d3d_fail(d, "CSU heap exhausted"); }
    }
    if (smp_n) {
        g->smp_base = d->smp_heap.alloc_range(smp_n);
        g->smp_count = smp_n;
        if (g->smp_base == UINT32_MAX) { sgl_d3d_release(g); return sgl_d3d_fail(d, "Sampler heap exhausted"); }
    }

    g->refs.reserve(l->count);
    std::vector<uint32_t> smp_indices(max_smp_binding, 0);
    uint32_t csu_cur = 0, smp_cur = 0, dyn_cur = 0;
    for (uint32_t li = 0; li < l->count; ++li) {
        const SglD3dEntry &e = l->entries[li];
        size_t wi = SIZE_MAX;
        for (size_t i = 0; i < l->count; ++i)
            if (words[i * 5] == e.binding) { wi = i; break; }
        if (wi == SIZE_MAX) { sgl_d3d_release(g); return 0; }
        uint32_t kind = static_cast<uint32_t>(words[wi * 5 + 1]);
        uint64_t handle = words[wi * 5 + 2];
        uint64_t offset = words[wi * 5 + 3];
        uint64_t size = words[wi * 5 + 4];

        if (e.is_dynamic) {
            auto *b = d3d_obj<SglD3dBuffer>(handle);
            if (!b) { sgl_d3d_release(g); return 0; }
            g->dyn_addrs[dyn_cur++] = b->gpu_addr + offset;
            sgl_d3d_retain(b);
            g->refs.push_back(b);
            g->buffers.push_back(b);
            g->buf_states.push_back(D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
            continue;
        }
        if (e.is_sampler) {
            auto *s = d3d_obj<SglD3dSampler>(handle);
            if (!s) { sgl_d3d_release(g); return 0; }
            d->device->CreateSampler(&s->desc, d->smp_heap.cpu(g->smp_base + smp_cur));
            smp_indices[e.binding] = s->heap_idx;
            smp_cur++;
            sgl_d3d_retain(s);
            g->refs.push_back(s);
            continue;
        }

        D3D12_CPU_DESCRIPTOR_HANDLE dst_h = d->csu_heap.cpu(g->csu_base + csu_cur++);
        if (kind == 1) {
            auto *b = d3d_obj<SglD3dBuffer>(handle);
            if (!b || offset > b->size || size > b->size - offset) { sgl_d3d_release(g); return 0; }
            uint64_t len = size ? size : (b->size - offset);
            if (e.is_cbv) {
                D3D12_CONSTANT_BUFFER_VIEW_DESC cbv{};
                cbv.BufferLocation = b->gpu_addr + offset;
                cbv.SizeInBytes = static_cast<UINT>((len + 255ULL) & ~255ULL);
                d->device->CreateConstantBufferView(&cbv, dst_h);
                g->buffers.push_back(b);
                g->buf_states.push_back(D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
            } else if (e.is_uav) {
                D3D12_UNORDERED_ACCESS_VIEW_DESC uav{};
                uav.Format = DXGI_FORMAT_R32_TYPELESS;
                uav.ViewDimension = D3D12_UAV_DIMENSION_BUFFER;
                uav.Buffer.FirstElement = offset / 4;
                uav.Buffer.NumElements = static_cast<UINT>(len / 4);
                uav.Buffer.Flags = D3D12_BUFFER_UAV_FLAG_RAW;
                d->device->CreateUnorderedAccessView(b->res, nullptr, &uav, dst_h);
                g->buffers.push_back(b);
                g->buf_states.push_back(D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            } else {
                D3D12_SHADER_RESOURCE_VIEW_DESC srv{};
                srv.Format = DXGI_FORMAT_R32_TYPELESS;
                srv.ViewDimension = D3D12_SRV_DIMENSION_BUFFER;
                srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
                srv.Buffer.FirstElement = offset / 4;
                srv.Buffer.NumElements = static_cast<UINT>(len / 4);
                srv.Buffer.Flags = D3D12_BUFFER_SRV_FLAG_RAW;
                d->device->CreateShaderResourceView(b->res, &srv, dst_h);
                g->buffers.push_back(b);
                g->buf_states.push_back(D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE | D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
            }
            sgl_d3d_retain(b);
            g->refs.push_back(b);
        } else if (kind == 3) {
            auto *v = d3d_obj<SglD3dView>(handle);
            if (!v) { sgl_d3d_release(g); return 0; }
            if (e.is_uav) {
                sgl_d3d_create_view_uav(d, v, dst_h);
                g->views.push_back({v, D3D12_RESOURCE_STATE_UNORDERED_ACCESS});
            } else {
                sgl_d3d_create_view_srv(d, v, dst_h);
                g->views.push_back({v, D3D12_RESOURCE_STATE_ALL_SHADER_RESOURCE});
            }
            sgl_d3d_retain(v);
            g->refs.push_back(v);
        } else if (kind == 4) {
            auto *t = d3d_obj<SglD3dTlas>(handle);
            if (!t) { sgl_d3d_release(g); return 0; }
            D3D12_SHADER_RESOURCE_VIEW_DESC srv{};
            srv.ViewDimension = D3D12_SRV_DIMENSION_RAYTRACING_ACCELERATION_STRUCTURE;
            srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
            srv.RaytracingAccelerationStructure.Location = t->gpu_addr;
            d->device->CreateShaderResourceView(nullptr, &srv, dst_h);
            sgl_d3d_retain(t);
            g->refs.push_back(t);
        } else {
            sgl_d3d_release(g);
            return 0;
        }
    }
    g->dyn_count = dyn_cur;

    if (smp_n && !g->create_sampler_indices(smp_indices.data(), max_smp_binding)) {
        sgl_d3d_release(g);
        return sgl_d3d_fail(d, "sampler index buffer creation failed");
    }
    return d3d_handle(g);
}

bool SglD3dGroup::create_sampler_indices(const uint32_t *indices, uint32_t count) {
    size_t bytes = count * sizeof(uint32_t);
    D3D12_HEAP_PROPERTIES hp{};
    hp.Type = D3D12_HEAP_TYPE_UPLOAD;
    D3D12_RESOURCE_DESC rd{};
    rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    rd.Width = (bytes + 255) & ~size_t(255);
    rd.Height = 1; rd.DepthOrArraySize = 1; rd.MipLevels = 1; rd.SampleDesc.Count = 1;
    rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    void *p = nullptr;
    D3D12_RANGE empty{0, 0};
    smp_idx_srv = dev->csu_heap.alloc_range(1);
    if (smp_idx_srv == UINT32_MAX ||
        FAILED(dev->device->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
                                                    D3D12_RESOURCE_STATE_GENERIC_READ, nullptr,
                                                    IID_PPV_ARGS(&smp_idx_buf))) ||
        FAILED(smp_idx_buf->Map(0, &empty, &p))) return false;
    std::memcpy(p, indices, bytes);
    smp_idx_buf->Unmap(0, nullptr);
    D3D12_SHADER_RESOURCE_VIEW_DESC srv{};
    srv.ViewDimension = D3D12_SRV_DIMENSION_BUFFER;
    srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    srv.Buffer.NumElements = count;
    srv.Buffer.StructureByteStride = sizeof(uint32_t);
    dev->device->CreateShaderResourceView(smp_idx_buf, &srv, dev->csu_heap.cpu(smp_idx_srv));
    return true;
}

extern "C" uint64_t sgl_group(uint64_t d, uint64_t layout, const uint64_t *words, size_t count) {
    if ((!words && count) || count % 3 || count > D3D_MAX_ENTRIES * 3) return 0;
    uint64_t ex[D3D_MAX_ENTRIES * 5];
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

extern "C" void sgl_retain(uint32_t kind, uint64_t handle) { (void)kind; sgl_d3d_retain(d3d_obj<void>(handle)); }
extern "C" void sgl_retain_view(uint64_t view) { sgl_retain(3, view); }
extern "C" void sgl_release(uint32_t kind, uint64_t handle) { (void)kind; sgl_d3d_release(d3d_obj<void>(handle)); }
