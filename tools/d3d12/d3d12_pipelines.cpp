// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct3D 12 pipelines: HLSL/DXIL/Slang/WGSL compilation, Root Signatures, Graphics & Compute PSOs.
#include "d3d12_internal.h"
#include <string>

static bool compile_stage_to_dxil(SglD3dDevice *d, SglD3dShader *sh, uint32_t stage,
                                  const uint64_t *layouts, size_t layout_count,
                                  const uint8_t *entry, size_t entry_len,
                                  const uint8_t *ov, size_t ov_len,
                                  std::vector<uint8_t> &out_dxil, bool &uses_naga_samplers) {
    if (!sh || !entry || !entry_len) return false;
    std::string entry_str(reinterpret_cast<const char *>(entry), entry_len);
    std::string ov_str = (ov && ov_len) ? std::string(reinterpret_cast<const char *>(ov), ov_len) : std::string();

    if (sh->language == SGL_D3D_DXIL && sh->length >= 4 && !std::memcmp(sh->source, "DXBC", 4)) {
        out_dxil.assign(sh->source, sh->source + sh->length);
        return true;
    }

    std::string hlsl;
    std::string final_entry = entry_str;
    if (sh->language == SGL_D3D_HLSL) {
        hlsl.assign(reinterpret_cast<const char *>(sh->source), sh->length);
    } else if (sh->language == SGL_D3D_SLANG) {
        SglHlslResult r{};
        if (!sgl_slang_to_hlsl(sh->source, sh->length, stage, entry_str.c_str(),
                               ov_str.empty() ? nullptr : ov_str.c_str(), &r)) {
            fprintf(stderr, "sgl.d3d12 slang error: %s\n", r.error ? r.error : "unknown");
            sgl_hlsl_free(&r);
            sgl_d3d_fail(d, "Slang -> HLSL failed");
            return false;
        }
        hlsl.assign(r.hlsl_source, r.hlsl_len);
        if (r.entry_name) final_entry = r.entry_name;
        sgl_hlsl_free(&r);
        ov_str.clear();
    } else {
        uses_naga_samplers = true;
        SglHlslResult r{};
        // Specialize unsized WGSL binding arrays before the DXIL cache hashes the HLSL.
        uint32_t bindings[D3D_MAX_GROUPS * D3D_MAX_ENTRIES][3];
        size_t count = 0;
        for (uint32_t group = 0; group < layout_count; ++group) {
            const auto *layout = d3d_obj<SglD3dLayout>(layouts[group]);
            for (uint32_t i = 0; i < layout->count; ++i) {
                const auto &e = layout->entries[i];
                if (!(e.visibility & stage)) continue;
                bindings[count][0] = group;
                bindings[count][1] = e.binding;
                bindings[count][2] = e.array_count;
                ++count;
            }
        }
        if (!sgl_wgsl_to_hlsl_with_layout(sh->source, sh->length, stage, entry, entry_len, ov, ov_len,
                                           bindings, count, &r)) {
            fprintf(stderr, "sgl.d3d12 wgsl error: %s\n", r.error ? r.error : "unknown");
            sgl_hlsl_free(&r);
            sgl_d3d_fail(d, "WGSL -> HLSL failed");
            return false;
        }
        hlsl.assign(r.hlsl_source, r.hlsl_len);
        if (r.entry_name) final_entry = r.entry_name;
        sgl_hlsl_free(&r);
        ov_str.clear();
    }

    SglDxilResult dxil{};
    if (!sgl_hlsl_to_dxil(hlsl.data(), hlsl.size(), stage, final_entry.c_str(),
                          ov_str.empty() ? nullptr : ov_str.c_str(), &dxil, sh->language == SGL_D3D_WGSL)) {
        fprintf(stderr, "sgl.d3d12 dxc error: %s\n", dxil.error ? dxil.error : "unknown");
        sgl_dxil_free(&dxil);
        sgl_d3d_fail(d, "HLSL -> DXIL failed");
        return false;
    }
    out_dxil.assign(dxil.dxil_bytes, dxil.dxil_bytes + dxil.dxil_len);
    sgl_dxil_free(&dxil);
    return true;
}

static ID3D12RootSignature *build_root_signature(SglD3dDevice *d, const uint64_t *layouts, size_t count,
                                                 bool allow_ia, bool uses_naga_samplers,
                                                 std::vector<SglD3dRootBinding> &root_map) {
    std::vector<D3D12_ROOT_PARAMETER1> params;
    std::vector<std::vector<D3D12_DESCRIPTOR_RANGE1>> range_storage;
    range_storage.reserve(count * 3 + 4);

    for (size_t g = 0; g < count; ++g) {
        auto *l = d3d_obj<SglD3dLayout>(layouts[g]);
        if (!l) return nullptr;

        std::vector<D3D12_DESCRIPTOR_RANGE1> csu_ranges;
        std::vector<D3D12_DESCRIPTOR_RANGE1> smp_ranges;
        uint8_t dyn_idx = 0;

        for (uint32_t i = 0; i < l->count; ++i) {
            const SglD3dEntry &e = l->entries[i];
            if (e.is_dynamic) {
                D3D12_ROOT_PARAMETER1 p{};
                p.ParameterType = D3D12_ROOT_PARAMETER_TYPE_CBV;
                p.Descriptor.ShaderRegister = e.binding;
                p.Descriptor.RegisterSpace = static_cast<UINT>(g);
                p.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
                root_map.push_back({static_cast<uint8_t>(g), 3, dyn_idx++, static_cast<uint8_t>(params.size())});
                params.push_back(p);
                continue;
            }
            D3D12_DESCRIPTOR_RANGE1 r{};
            r.NumDescriptors = e.array_count;
            r.BaseShaderRegister = e.binding;
            r.RegisterSpace = static_cast<UINT>(g);
            r.OffsetInDescriptorsFromTableStart = D3D12_DESCRIPTOR_RANGE_OFFSET_APPEND;
            if (e.is_sampler) {
                r.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER;
                smp_ranges.push_back(r);
            } else {
                r.RangeType = e.is_cbv ? D3D12_DESCRIPTOR_RANGE_TYPE_CBV
                            : e.is_uav ? D3D12_DESCRIPTOR_RANGE_TYPE_UAV
                                       : D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
                r.Flags = D3D12_DESCRIPTOR_RANGE_FLAG_DATA_VOLATILE | D3D12_DESCRIPTOR_RANGE_FLAG_DESCRIPTORS_VOLATILE;
                csu_ranges.push_back(r);
            }
        }

        if (!csu_ranges.empty()) {
            range_storage.push_back(std::move(csu_ranges));
            D3D12_ROOT_PARAMETER1 p{};
            p.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
            p.DescriptorTable.NumDescriptorRanges = static_cast<UINT>(range_storage.back().size());
            p.DescriptorTable.pDescriptorRanges = range_storage.back().data();
            p.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
            root_map.push_back({static_cast<uint8_t>(g), 1, 0, static_cast<uint8_t>(params.size())});
            params.push_back(p);
        }
        if (!smp_ranges.empty() && !uses_naga_samplers) {
            range_storage.push_back(std::move(smp_ranges));
            D3D12_ROOT_PARAMETER1 p{};
            p.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
            p.DescriptorTable.NumDescriptorRanges = static_cast<UINT>(range_storage.back().size());
            p.DescriptorTable.pDescriptorRanges = range_storage.back().data();
            p.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
            root_map.push_back({static_cast<uint8_t>(g), 2, 0, static_cast<uint8_t>(params.size())});
            params.push_back(p);
        }
        if (!smp_ranges.empty() && uses_naga_samplers) {
            D3D12_DESCRIPTOR_RANGE1 r{};
            r.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
            r.NumDescriptors = 1;
            r.BaseShaderRegister = static_cast<UINT>(g);
            r.RegisterSpace = 253;
            r.OffsetInDescriptorsFromTableStart = 0;
            range_storage.push_back({r});
            D3D12_ROOT_PARAMETER1 p{};
            p.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
            p.DescriptorTable.NumDescriptorRanges = 1;
            p.DescriptorTable.pDescriptorRanges = range_storage.back().data();
            p.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
            root_map.push_back({static_cast<uint8_t>(g), 4, 0, static_cast<uint8_t>(params.size())});
            params.push_back(p);
        }
    }

    if (uses_naga_samplers) {
        for (UINT space = 254; space <= 255; ++space) {
            D3D12_DESCRIPTOR_RANGE1 r{};
            r.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER;
            r.NumDescriptors = D3D_SMP_HEAP_CAP;
            // Naga indexes the entire heap. Other groups can still allocate
            // or recycle slots while this table is bound.
            r.Flags = D3D12_DESCRIPTOR_RANGE_FLAG_DESCRIPTORS_VOLATILE;
            r.BaseShaderRegister = 0;
            r.RegisterSpace = space;
            r.OffsetInDescriptorsFromTableStart = 0;
            range_storage.push_back({r});
            D3D12_ROOT_PARAMETER1 p{};
            p.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
            p.DescriptorTable.NumDescriptorRanges = 1;
            p.DescriptorTable.pDescriptorRanges = range_storage.back().data();
            p.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
            root_map.push_back({0, 5, 0, static_cast<uint8_t>(params.size())});
            params.push_back(p);
        }
    }

    D3D12_VERSIONED_ROOT_SIGNATURE_DESC rsd{};
    rsd.Version = D3D_ROOT_SIGNATURE_VERSION_1_1;
    rsd.Desc_1_1.NumParameters = static_cast<UINT>(params.size());
    rsd.Desc_1_1.pParameters = params.empty() ? nullptr : params.data();
    rsd.Desc_1_1.Flags = allow_ia ? D3D12_ROOT_SIGNATURE_FLAG_ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT
                                  : D3D12_ROOT_SIGNATURE_FLAG_NONE;

    ID3DBlob *blob = nullptr;
    ID3DBlob *err = nullptr;
    HRESULT hr = D3D12SerializeVersionedRootSignature(&rsd, &blob, &err);
    if (FAILED(hr) || !blob) {
        if (err) {
            fprintf(stderr, "sgl.d3d12 root sig error: %.*s\n",
                    static_cast<int>(err->GetBufferSize()), static_cast<const char *>(err->GetBufferPointer()));
            err->Release();
        }
        sgl_d3d_fail(d, "root signature serialization failed");
        return nullptr;
    }
    ID3D12RootSignature *rs = nullptr;
    hr = d->device->CreateRootSignature(0, blob->GetBufferPointer(), blob->GetBufferSize(), IID_PPV_ARGS(&rs));
    blob->Release();
    if (err) err->Release();
    if (FAILED(hr)) {
        sgl_d3d_fail(d, "CreateRootSignature failed");
        return nullptr;
    }
    return rs;
}

static DXGI_FORMAT vertex_format(uint32_t f) {
    switch (f) {
        case 1: return DXGI_FORMAT_R32G32_FLOAT;
        case 2: return DXGI_FORMAT_R32G32B32_FLOAT;
        case 3: return DXGI_FORMAT_R32G32B32A32_FLOAT;
        case 4: return DXGI_FORMAT_R16G16B16A16_UNORM;
        case 5: return DXGI_FORMAT_R32_FLOAT;
        case 6: return DXGI_FORMAT_R32_UINT;
        default: return DXGI_FORMAT_UNKNOWN;
    }
}

static D3D12_RENDER_TARGET_BLEND_DESC blend_desc(uint32_t bl, uint32_t mask) {
    D3D12_RENDER_TARGET_BLEND_DESC b{};
    b.RenderTargetWriteMask = static_cast<UINT8>(mask & 0xfu);
    b.BlendOp = D3D12_BLEND_OP_ADD;
    b.BlendOpAlpha = D3D12_BLEND_OP_ADD;
    switch (bl) {
        case 0: b.BlendEnable = FALSE; break;
        case 1:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_SRC_ALPHA; b.DestBlend = D3D12_BLEND_INV_SRC_ALPHA;
            b.SrcBlendAlpha = D3D12_BLEND_ZERO; b.DestBlendAlpha = D3D12_BLEND_ONE;
            break;
        case 2:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_ONE; b.DestBlend = D3D12_BLEND_ONE;
            b.SrcBlendAlpha = D3D12_BLEND_ONE; b.DestBlendAlpha = D3D12_BLEND_ONE;
            break;
        case 3:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_ONE; b.DestBlend = D3D12_BLEND_INV_SRC_ALPHA;
            b.SrcBlendAlpha = D3D12_BLEND_ONE; b.DestBlendAlpha = D3D12_BLEND_INV_SRC_ALPHA;
            break;
        case 4:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_SRC_ALPHA; b.DestBlend = D3D12_BLEND_INV_SRC_ALPHA;
            b.SrcBlendAlpha = D3D12_BLEND_ONE; b.DestBlendAlpha = D3D12_BLEND_INV_SRC_ALPHA;
            break;
        case 5:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_SRC_ALPHA; b.DestBlend = D3D12_BLEND_ONE;
            b.SrcBlendAlpha = D3D12_BLEND_ZERO; b.DestBlendAlpha = D3D12_BLEND_ONE;
            break;
        case 6:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_ONE; b.DestBlend = D3D12_BLEND_ONE; b.BlendOp = D3D12_BLEND_OP_MAX;
            b.SrcBlendAlpha = D3D12_BLEND_ONE; b.DestBlendAlpha = D3D12_BLEND_ONE; b.BlendOpAlpha = D3D12_BLEND_OP_MAX;
            break;
        case 7:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_ONE; b.DestBlend = D3D12_BLEND_SRC_ALPHA;
            b.SrcBlendAlpha = D3D12_BLEND_ZERO; b.DestBlendAlpha = D3D12_BLEND_ONE;
            break;
        case 8:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_ONE; b.DestBlend = D3D12_BLEND_ONE;
            b.SrcBlendAlpha = D3D12_BLEND_ONE; b.DestBlendAlpha = D3D12_BLEND_ZERO;
            break;
        case 9:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_BLEND_FACTOR; b.DestBlend = D3D12_BLEND_INV_BLEND_FACTOR;
            b.SrcBlendAlpha = D3D12_BLEND_BLEND_FACTOR; b.DestBlendAlpha = D3D12_BLEND_INV_BLEND_FACTOR;
            break;
        case 10:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_ZERO; b.DestBlend = D3D12_BLEND_SRC_ALPHA;
            b.SrcBlendAlpha = D3D12_BLEND_ZERO; b.DestBlendAlpha = D3D12_BLEND_ONE;
            break;
        case 11:
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_BLEND_FACTOR; b.DestBlend = D3D12_BLEND_ZERO;
            b.SrcBlendAlpha = D3D12_BLEND_BLEND_FACTOR; b.DestBlendAlpha = D3D12_BLEND_ZERO;
            break;
        default: break;
    }
    return b;
}

static void destroy_rpipe(void *p) {
    auto *rp = static_cast<SglD3dRenderPipeline *>(p);
    com_release(rp->pso);
    com_release(rp->root_sig);
}

extern "C" uint64_t sgl_pipeline_3d(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                                    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                                    const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len,
                                    const uint8_t *ov, size_t ov_len, const uint32_t *attribs, size_t attribs_len) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    auto *sh = d3d_obj<SglD3dShader>(shader);
    if (!d || !sh || !valid_layouts(layouts, layouts_len) ||
        !valid_pipeline(vs_len, fs_len, targets, targets_len, state, state_len, attribs, attribs_len))
        return 0;

    std::vector<uint8_t> vs_dxil, fs_dxil;
    bool uses_naga = false;
    if (!compile_stage_to_dxil(d, sh, 1, layouts, layouts_len, vs, vs_len, ov, ov_len, vs_dxil, uses_naga)) return 0;
    if (fs_len && !compile_stage_to_dxil(d, sh, 2, layouts, layouts_len, fs, fs_len, ov, ov_len, fs_dxil, uses_naga)) return 0;

    std::vector<SglD3dRootBinding> root_map;
    ID3D12RootSignature *rs = build_root_signature(d, layouts, layouts_len, attribs_len > 0, uses_naga, root_map);
    if (!rs) return 0;

    D3D12_INPUT_ELEMENT_DESC elems[MAX_ATTRIBUTES]{};
    uint32_t strides[MAX_SLOTS]{};
    uint32_t elem_count = 0;
    for (size_t i = 0; i < attribs_len; i += 6) {
        uint32_t slot = attribs[i], stride = attribs[i + 1], step = attribs[i + 2];
        uint32_t loc = attribs[i + 3], off = attribs[i + 4], fmt = attribs[i + 5];
        strides[slot] = stride;
        elems[elem_count++] = {
            "LOC", loc, vertex_format(fmt), slot, off,
            step ? D3D12_INPUT_CLASSIFICATION_PER_INSTANCE_DATA : D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA,
            step ? 1u : 0u,
        };
    }

    D3D12_GRAPHICS_PIPELINE_STATE_DESC desc{};
    desc.pRootSignature = rs;
    desc.VS = {vs_dxil.data(), vs_dxil.size()};
    if (!fs_dxil.empty()) desc.PS = {fs_dxil.data(), fs_dxil.size()};
    desc.InputLayout = {elem_count ? elems : nullptr, elem_count};
    desc.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    desc.SampleMask = UINT_MAX;
    desc.SampleDesc.Count = state[0] == 4 ? 4u : 1u;

    float slope = 0.0f;
    std::memcpy(&slope, &state[8], sizeof(slope));
    desc.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    desc.RasterizerState.CullMode = state[2] == 1 ? D3D12_CULL_MODE_FRONT
                                  : state[2] == 2 ? D3D12_CULL_MODE_BACK : D3D12_CULL_MODE_NONE;
    desc.RasterizerState.FrontCounterClockwise = (state[3] & 1u) ? FALSE : TRUE;
    desc.RasterizerState.DepthBias = static_cast<INT>(state[7]);
    desc.RasterizerState.SlopeScaledDepthBias = slope;
    desc.RasterizerState.DepthClipEnable = (state[3] & 2u) ? FALSE : TRUE;

    desc.DSVFormat = state[4] ? sgl_d3d_format(state[4]) : DXGI_FORMAT_UNKNOWN;
    desc.DepthStencilState.DepthEnable = (state[4] && state[4] != 22 && state[6] != 0) ? TRUE : FALSE;
    desc.DepthStencilState.DepthWriteMask = state[5] ? D3D12_DEPTH_WRITE_MASK_ALL : D3D12_DEPTH_WRITE_MASK_ZERO;
    desc.DepthStencilState.DepthFunc = state[6] ? sgl_d3d_compare(state[6]) : D3D12_COMPARISON_FUNC_ALWAYS;
    desc.DepthStencilState.StencilEnable = state[9] != 0 ? TRUE : FALSE;
    desc.DepthStencilState.StencilReadMask = 0xff;
    desc.DepthStencilState.StencilWriteMask = state[9] == 1 ? 0xff : 0x00;
    D3D12_DEPTH_STENCILOP_DESC sop{
        D3D12_STENCIL_OP_KEEP, D3D12_STENCIL_OP_KEEP,
        state[9] == 1 ? D3D12_STENCIL_OP_REPLACE : D3D12_STENCIL_OP_KEEP,
        state[9] == 2 ? D3D12_COMPARISON_FUNC_EQUAL
                      : state[9] == 3 ? D3D12_COMPARISON_FUNC_NOT_EQUAL : D3D12_COMPARISON_FUNC_ALWAYS,
    };
    desc.DepthStencilState.FrontFace = sop;
    desc.DepthStencilState.BackFace = sop;

    desc.BlendState.IndependentBlendEnable = TRUE;
    uint32_t cc = static_cast<uint32_t>(targets_len / 3);
    desc.NumRenderTargets = cc;
    for (uint32_t i = 0; i < cc; ++i) {
        desc.RTVFormats[i] = targets[i * 3] ? sgl_d3d_format(targets[i * 3]) : DXGI_FORMAT_UNKNOWN;
        desc.BlendState.RenderTarget[i] = blend_desc(targets[i * 3 + 1], targets[i * 3 + 2]);
    }

    ID3D12PipelineState *pso = nullptr;
    if (FAILED(d->device->CreateGraphicsPipelineState(&desc, IID_PPV_ARGS(&pso)))) {
        rs->Release();
        return sgl_d3d_fail(d, "CreateGraphicsPipelineState failed");
    }

    auto *rp = new SglD3dRenderPipeline();
    sgl_d3d_obj_init(rp, 8, d, destroy_rpipe);
    rp->root_sig = rs;
    rp->pso = pso;
    rp->topology = state[1] ? D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP : D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    std::memcpy(rp->strides, strides, sizeof(strides));
    rp->root_map = std::move(root_map);
    return d3d_handle(rp);
}

extern "C" uint64_t sgl_pipeline_ex(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                                    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                                    const uint32_t *targets, size_t tw, uint32_t samples, uint32_t depth,
                                    const uint8_t *ov, size_t ov_len, const uint32_t *attribs, size_t count) {
    if (tw % 3 || tw > 12) return 0;
    uint64_t ls[2];
    size_t lc = 0;
    if (l0) ls[lc++] = l0;
    if (l1) ls[lc++] = l1;
    uint32_t t3d[12];
    for (size_t i = 0; i < tw; i += 3) {
        t3d[i] = targets[i];
        t3d[i + 1] = targets[i + 1];
        t3d[i + 2] = targets[i + 2] ? targets[i + 2] : 15u;
    }
    float slope = depth == 3 ? 1.2f : 0.0f;
    uint32_t slope_u = 0;
    std::memcpy(&slope_u, &slope, sizeof(slope_u));
    uint32_t state[10] = {
        samples ? samples : 1u, 0, 0, 0,
        depth ? 6u : 0u, depth >= 2 ? 1u : 0u, depth ? 1u : 0u,
        depth == 3 ? 1u : 0u, slope_u, 0,
    };
    return sgl_pipeline_3d(d, sh, ls, lc, vs, vs_len, fs, fs_len, t3d, tw, state, 10, ov, ov_len, attribs, count);
}

extern "C" uint64_t sgl_pipeline(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                                 const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                                 uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
                                 const uint8_t *override_name, size_t name_len, const uint32_t *attribs, size_t count) {
    uint32_t target[3] = {format, blend, 15u};
    char ov[260];
    size_t ov_len = 0;
    if (override_name && name_len && name_len < 250) {
        std::memcpy(ov, override_name, name_len);
        ov[name_len] = '=';
        ov[name_len + 1] = '1';
        ov_len = name_len + 2;
    }
    return sgl_pipeline_ex(d, sh, l0, l1, vs, vs_len, fs, fs_len,
                           format ? target : nullptr, format ? 3 : 0,
                           samples, depth, reinterpret_cast<const uint8_t *>(ov), ov_len, attribs, count);
}

static void destroy_cpipe(void *p) {
    auto *cp = static_cast<SglD3dComputePipeline *>(p);
    com_release(cp->pso);
    com_release(cp->root_sig);
}

extern "C" uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                                            const uint8_t *entry, size_t entry_len, const uint8_t *ov, size_t ov_len) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    auto *sh = d3d_obj<SglD3dShader>(shader);
    if (!d || !sh || !valid_layouts(layouts, layouts_len) || !entry || !entry_len) return 0;

    std::vector<uint8_t> cs_dxil;
    bool uses_naga = false;
    if (!compile_stage_to_dxil(d, sh, 4, layouts, layouts_len, entry, entry_len, ov, ov_len, cs_dxil, uses_naga)) return 0;

    std::vector<SglD3dRootBinding> root_map;
    ID3D12RootSignature *rs = build_root_signature(d, layouts, layouts_len, false, uses_naga, root_map);
    if (!rs) return 0;

    D3D12_COMPUTE_PIPELINE_STATE_DESC desc{};
    desc.pRootSignature = rs;
    desc.CS = {cs_dxil.data(), cs_dxil.size()};

    ID3D12PipelineState *pso = nullptr;
    if (FAILED(d->device->CreateComputePipelineState(&desc, IID_PPV_ARGS(&pso)))) {
        rs->Release();
        return sgl_d3d_fail(d, "CreateComputePipelineState failed");
    }

    auto *cp = new SglD3dComputePipeline();
    sgl_d3d_obj_init(cp, 9, d, destroy_cpipe);
    cp->root_sig = rs;
    cp->pso = pso;
    cp->root_map = std::move(root_map);
    return d3d_handle(cp);
}

extern "C" uint64_t sgl_compute_pipeline(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                                         const uint8_t *entry, size_t entry_len, const uint8_t *ov, size_t ov_len) {
    uint64_t ls[2];
    size_t lc = 0;
    if (l0) ls[lc++] = l0;
    if (l1) ls[lc++] = l1;
    return sgl_compute_pipeline_ex(d, sh, ls, lc, entry, entry_len, ov, ov_len);
}
