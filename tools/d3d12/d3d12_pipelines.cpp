// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct3D 12 pipelines: HLSL/DXIL/Slang compilation, Root Signatures, Graphics & Compute PSOs.
#include "d3d12_internal.h"
#include <string>

static bool compile_stage_to_dxil(SglD3dDevice *d, SglD3dShader *sh, uint32_t stage,
                                  const uint64_t *layouts, size_t layout_count,
                                  const uint8_t *entry, size_t entry_len,
                                  const uint8_t *ov, size_t ov_len,
                                  std::vector<uint8_t> &out_dxil, bool &uses_builtins,
                                  std::vector<uint32_t> *fragment_inputs = nullptr) {
    if (!sh || !entry || !entry_len || std::memchr(entry, 0, entry_len) ||
        (ov_len && (!ov || std::memchr(ov, 0, ov_len)))) return false;
    std::string entry_str(reinterpret_cast<const char *>(entry), entry_len);
    std::string ov_str = (ov && ov_len) ? std::string(reinterpret_cast<const char *>(ov), ov_len) : std::string();

    if (sh->language == SGL_D3D_DXIL) {
        out_dxil.assign(sh->source, sh->source + sh->length);
        return true;
    }

    std::string hlsl;
    if (sh->language == SGL_D3D_HLSL) {
        hlsl.assign(reinterpret_cast<const char *>(sh->source), sh->length);
    } else {
        SglSpvResult spv{};
        if (!sgl_slang_to_spv(sh->source, sh->length, stage, entry_str.c_str(), ov_str.c_str(), &spv)) {
            fprintf(stderr, "sgl.d3d12 Slang (%s): %s\n", entry_str.c_str(), spv.error ? spv.error : "unknown");
            sgl_spv_free(&spv);
            sgl_d3d_fail(d, "Slang -> SPIR-V failed");
            return false;
        }
        SglD3dRayLayout arrays[D3D_MAX_GROUPS]{};
        for (size_t group = 0; group < layout_count; ++group) {
            const auto *layout = d3d_obj<SglD3dLayout>(layouts[group]);
            if (layout->is_ray_maps)
                arrays[group] = {layout->entries[0].array_count, layout->entries[1].array_count};
        }
        bool auxiliary = false;
        bool ok = sgl_spv_to_hlsl(spv, arrays, layout_count, hlsl, auxiliary, fragment_inputs);
        sgl_spv_free(&spv);
        if (!ok) {
            sgl_d3d_fail(d, "SPIR-V -> HLSL failed");
            return false;
        }
        uses_builtins |= auxiliary;
        entry_str = "main";
        ov_str.clear(); // Already specialized by Slang.
    }

    SglDxilResult dxil{};
    if (!sgl_hlsl_to_dxil(hlsl.data(), hlsl.size(), stage, entry_str.c_str(),
                          ov_str.empty() ? nullptr : ov_str.c_str(), &dxil)) {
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
                                                 bool allow_ia, UINT builtin_words,
                                                 std::vector<SglD3dRootBinding> &root_map) {
    std::vector<D3D12_ROOT_PARAMETER1> params;
    std::vector<std::vector<D3D12_DESCRIPTOR_RANGE1>> range_storage;
    range_storage.reserve(count * 2);

    // Reserve parameter zero for the SPIRV-Cross auxiliary buffer when present.
    if (builtin_words) {
        D3D12_ROOT_PARAMETER1 p{};
        p.ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        p.Constants = {0, SGL_D3D_BUILTIN_SPACE, builtin_words};
        p.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
        params.push_back(p);
    }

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
        if (!smp_ranges.empty()) {
            range_storage.push_back(std::move(smp_ranges));
            D3D12_ROOT_PARAMETER1 p{};
            p.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
            p.DescriptorTable.NumDescriptorRanges = static_cast<UINT>(range_storage.back().size());
            p.DescriptorTable.pDescriptorRanges = range_storage.back().data();
            p.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
            root_map.push_back({static_cast<uint8_t>(g), 2, 0, static_cast<uint8_t>(params.size())});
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
        case 12: // premultiplied RGB, attenuate destination alpha only
            b.BlendEnable = TRUE;
            b.SrcBlend = D3D12_BLEND_ONE; b.DestBlend = D3D12_BLEND_INV_SRC_ALPHA;
            b.SrcBlendAlpha = bl == 12 ? D3D12_BLEND_ZERO : D3D12_BLEND_ONE;
            b.DestBlendAlpha = D3D12_BLEND_INV_SRC_ALPHA;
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

// ExecuteIndirect signatures that change root constants belong to the PSO's
// root signature. The record starts with the offsets/grid, then the draw/dispatch.
static bool builtin_signature(SglD3dDevice *d, ID3D12RootSignature *root, D3D12_INDIRECT_ARGUMENT_TYPE type,
                              UINT command_size, UINT builtin_words, ID3D12CommandSignature **out) {
    D3D12_INDIRECT_ARGUMENT_DESC args[2]{};
    args[0].Type = D3D12_INDIRECT_ARGUMENT_TYPE_CONSTANT;
    args[0].Constant.Num32BitValuesToSet = builtin_words;
    args[1].Type = type;
    D3D12_COMMAND_SIGNATURE_DESC desc{};
    desc.NumArgumentDescs = 2;
    desc.pArgumentDescs = args;
    desc.ByteStride = command_size + builtin_words * sizeof(uint32_t);
    return SUCCEEDED(d->device->CreateCommandSignature(&desc, root, IID_PPV_ARGS(out)));
}

static void destroy_rpipe(void *p) {
    auto *rp = static_cast<SglD3dRenderPipeline *>(p);
    com_release(rp->draw_with_offsets);
    com_release(rp->indexed_with_offsets);
    com_release(rp->pso);
    com_release(rp->root_sig);
}

static uint64_t render_pipeline(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                                const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                                const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len,
                                const uint8_t *ov, size_t ov_len, const uint32_t *attribs, size_t attribs_len,
                                bool is_3d) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    auto *sh = d3d_obj<SglD3dShader>(shader);
    if (!d || !sh || !valid_layouts(layouts, layouts_len) ||
        !valid_pipeline(vs_len, fs_len, targets, targets_len, state, state_len, attribs, attribs_len, is_3d))
        return 0;

    std::vector<uint8_t> vs_dxil, fs_dxil;
    std::vector<uint32_t> fragment_inputs;
    bool uses_builtins = false;
    if (fs_len && !compile_stage_to_dxil(d, sh, 2, layouts, layouts_len, fs, fs_len, ov, ov_len,
                                         fs_dxil, uses_builtins, &fragment_inputs)) return 0;
    if (!compile_stage_to_dxil(d, sh, 1, layouts, layouts_len, vs, vs_len, ov, ov_len,
                               vs_dxil, uses_builtins, fs_len ? &fragment_inputs : nullptr)) return 0;

    std::vector<SglD3dRootBinding> root_map;
    ID3D12RootSignature *rs = build_root_signature(d, layouts, layouts_len, attribs_len > 0, uses_builtins ? 2 : 0, root_map);
    if (!rs) return 0;

    D3D12_INPUT_ELEMENT_DESC elems[MAX_ATTRIBUTES]{};
    uint32_t strides[MAX_SLOTS]{};
    uint32_t elem_count = 0;
    for (size_t i = 0; i < attribs_len; i += 6) {
        uint32_t slot = attribs[i], stride = attribs[i + 1], step = attribs[i + 2];
        uint32_t loc = attribs[i + 3], off = attribs[i + 4], fmt = attribs[i + 5];
        strides[slot] = stride;
        elems[elem_count++] = {
            sh->language == SGL_D3D_SLANG ? "TEXCOORD" : "LOC", loc, vertex_format(fmt), slot, off,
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
        uint32_t mask = targets[i * 3 + 2];
        desc.BlendState.RenderTarget[i] = blend_desc(targets[i * 3 + 1], !is_3d && !mask ? 15u : mask);
    }

    ID3D12PipelineState *pso = nullptr;
    HRESULT hr = d->device->CreateGraphicsPipelineState(&desc, IID_PPV_ARGS(&pso));
    if (FAILED(hr)) {
        rs->Release();
        char message[640];
        std::snprintf(message, sizeof(message), "CreateGraphicsPipelineState failed (VS %.*s, PS %.*s, 0x%08lx)",
                      static_cast<int>(vs_len), reinterpret_cast<const char *>(vs),
                      fs_len ? static_cast<int>(fs_len) : 4, fs_len ? reinterpret_cast<const char *>(fs) : "none", hr);
        return sgl_d3d_fail(d, message);
    }

    auto *rp = new SglD3dRenderPipeline();
    sgl_d3d_obj_init(rp, 8, d, destroy_rpipe);
    rp->root_sig = rs;
    rp->pso = pso;
    if (uses_builtins &&
        (!builtin_signature(d, rs, D3D12_INDIRECT_ARGUMENT_TYPE_DRAW,
                            sizeof(D3D12_DRAW_ARGUMENTS), 2, &rp->draw_with_offsets) ||
         !builtin_signature(d, rs, D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED,
                            sizeof(D3D12_DRAW_INDEXED_ARGUMENTS), 2, &rp->indexed_with_offsets))) {
        sgl_d3d_release(rp);
        return sgl_d3d_fail(d, "CreateCommandSignature for draw offsets failed");
    }
    rp->topology = state[1] ? D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP : D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    std::memcpy(rp->strides, strides, sizeof(strides));
    rp->root_map = std::move(root_map);
    return d3d_handle(rp);
}

static thread_local uint64_t pipeline_creations;
extern "C" uint64_t sgl_pipeline_creations(void) { return pipeline_creations; }

extern "C" uint64_t sgl_pipeline_3d(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                                    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                                    const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len,
                                    const uint8_t *ov, size_t ov_len, const uint32_t *attribs, size_t attribs_len) {
    uint64_t id = render_pipeline(device, shader, layouts, layouts_len, vs, vs_len, fs, fs_len, targets, targets_len,
                           state, state_len, ov, ov_len, attribs, attribs_len, true);
    if (id) ++pipeline_creations;
    return id;
}

extern "C" uint64_t sgl_pipeline_ex(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                                    const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                                    const uint32_t *targets, size_t tw, uint32_t samples, uint32_t depth,
                                    const uint8_t *ov, size_t ov_len, const uint32_t *attribs, size_t count) {
    uint64_t ls[2];
    size_t lc = 0;
    if (l0) ls[lc++] = l0;
    if (l1) ls[lc++] = l1;
    float slope = depth == 3 ? 1.2f : 0.0f;
    uint32_t slope_u = 0;
    std::memcpy(&slope_u, &slope, sizeof(slope_u));
    uint32_t state[10] = {
        samples ? samples : 1u, 0, 0, 0,
        depth ? 6u : 0u, depth >= 2 ? 1u : 0u, depth ? 1u : 0u,
        depth == 3 ? 1u : 0u, slope_u, 0,
    };
    return render_pipeline(d, sh, ls, lc, vs, vs_len, fs, fs_len, targets, tw, state, 10, ov, ov_len,
                           attribs, count, false);
}

extern "C" uint64_t sgl_pipeline(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                                 const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                                 uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
                                 const uint8_t *override_name, size_t name_len, const uint32_t *attribs, size_t count) {
    if (blend > 3) return 0;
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
    com_release(cp->dispatch_with_grid);
    com_release(cp->pso);
    com_release(cp->root_sig);
}

static uint64_t compute_pipeline_impl(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                                            const uint8_t *entry, size_t entry_len, const uint8_t *ov, size_t ov_len) {
    auto *d = d3d_obj<SglD3dDevice>(device);
    auto *sh = d3d_obj<SglD3dShader>(shader);
    if (!d || !sh || !valid_layouts(layouts, layouts_len) || !entry || !entry_len) return 0;

    std::vector<uint8_t> cs_dxil;
    bool uses_builtins = false;
    if (!compile_stage_to_dxil(d, sh, 4, layouts, layouts_len, entry, entry_len, ov, ov_len, cs_dxil, uses_builtins)) return 0;

    std::vector<SglD3dRootBinding> root_map;
    ID3D12RootSignature *rs = build_root_signature(d, layouts, layouts_len, false, uses_builtins ? 3 : 0, root_map);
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
    if (uses_builtins && !builtin_signature(d, rs, D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH,
                                            sizeof(D3D12_DISPATCH_ARGUMENTS), 3, &cp->dispatch_with_grid)) {
        sgl_d3d_release(cp);
        return sgl_d3d_fail(d, "CreateCommandSignature for dispatch grid failed");
    }
    cp->root_map = std::move(root_map);
    return d3d_handle(cp);
}

extern "C" uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                                            const uint8_t *entry, size_t entry_len, const uint8_t *ov, size_t ov_len) {
    uint64_t id = compute_pipeline_impl(device, shader, layouts, layouts_len, entry, entry_len, ov, ov_len);
    if (id) ++pipeline_creations;
    return id;
}

extern "C" uint64_t sgl_compute_pipeline(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                                         const uint8_t *entry, size_t entry_len, const uint8_t *ov, size_t ov_len) {
    uint64_t ls[2];
    size_t lc = 0;
    if (l0) ls[lc++] = l0;
    if (l1) ls[lc++] = l1;
    return compute_pipeline_impl(d, sh, ls, lc, entry, entry_len, ov, ov_len);
}
