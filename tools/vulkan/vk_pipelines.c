// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct Vulkan 1.3 pipelines: SPIR-V / Slang / WGSL shaders, graphics (dynamic rendering), compute.
#include "vk_internal.h"

static bool decode_base64(const uint8_t *in, size_t len, uint8_t **out_bytes, size_t *out_len) {
    static const int8_t T[256] = {
        ['A']=0,['B']=1,['C']=2,['D']=3,['E']=4,['F']=5,['G']=6,['H']=7,['I']=8,['J']=9,
        ['K']=10,['L']=11,['M']=12,['N']=13,['O']=14,['P']=15,['Q']=16,['R']=17,['S']=18,['T']=19,
        ['U']=20,['V']=21,['W']=22,['X']=23,['Y']=24,['Z']=25,['a']=26,['b']=27,['c']=28,['d']=29,
        ['e']=30,['f']=31,['g']=32,['h']=33,['i']=34,['j']=35,['k']=36,['l']=37,['m']=38,['n']=39,
        ['o']=40,['p']=41,['q']=42,['r']=43,['s']=44,['t']=45,['u']=46,['v']=47,['w']=48,['x']=49,
        ['y']=50,['z']=51,['0']=52,['1']=53,['2']=54,['3']=55,['4']=56,['5']=57,['6']=58,['7']=59,
        ['8']=60,['9']=61,['+']=62,['/']=63,
    };
    uint8_t *buf = malloc((len / 4 + 1) * 3);
    if (!buf) return false;
    size_t out = 0;
    uint32_t acc = 0;
    int bits = 0;
    for (size_t i = 0; i < len; ++i) {
        uint8_t c = in[i];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') continue;
        if (c == '=') break;
        if (c != 'A' && T[c] == 0) { free(buf); return false; }
        acc = (acc << 6) | (uint32_t)T[c];
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            buf[out++] = (uint8_t)((acc >> bits) & 0xffu);
        }
    }
    if (out < 4 || (out % 4) != 0) { free(buf); return false; }
    *out_bytes = buf;
    *out_len = out;
    return true;
}

// Parse //sgl:spv container:
//   //sgl:spv\n<base64-spirv>
// or multi-entry:
//   //sgl:spv <entry>\n<base64-spirv>\n//sgl:spv <entry2>\n...
// or raw binary SPIR-V starting with magic 0x07230203.
static bool extract_embedded_spv(const uint8_t *src, size_t len, const char *entry,
                                 uint32_t **out_words, size_t *out_word_count) {
    if (len >= 4 && (len % 4) == 0 && src[0] == 0x03 && src[1] == 0x02 && src[2] == 0x23 && src[3] == 0x07) {
        uint32_t *w = malloc(len);
        if (!w) return false;
        memcpy(w, src, len);
        *out_words = w;
        *out_word_count = len / 4;
        return true;
    }
    if (len < 9 || memcmp(src, "//sgl:spv", 9) != 0) return false;
    const uint8_t *p = src, *end = src + len;
    while (p < end) {
        if ((size_t)(end - p) < 9 || memcmp(p, "//sgl:spv", 9) != 0) break;
        p += 9;
        const uint8_t *nl = memchr(p, '\n', (size_t)(end - p));
        if (!nl) return false;
        const uint8_t *name_s = p;
        while (name_s < nl && (*name_s == ' ' || *name_s == '\t')) name_s++;
        const uint8_t *name_e = nl;
        while (name_e > name_s && (name_e[-1] == ' ' || name_e[-1] == '\t' || name_e[-1] == '\r')) name_e--;
        bool match = (name_s == name_e) ||
                     (entry && strlen(entry) == (size_t)(name_e - name_s) &&
                      memcmp(name_s, entry, (size_t)(name_e - name_s)) == 0);
        const uint8_t *body_s = nl + 1;
        const uint8_t *body_e = body_s;
        while (body_e < end) {
            if (body_e == body_s || body_e[-1] == '\n') {
                if ((size_t)(end - body_e) >= 9 && memcmp(body_e, "//sgl:spv", 9) == 0) break;
            }
            body_e++;
        }
        if (match) {
            uint8_t *bytes = NULL;
            size_t blen = 0;
            if (!decode_base64(body_s, (size_t)(body_e - body_s), &bytes, &blen)) return false;
            *out_words = (uint32_t *)bytes;
            *out_word_count = blen / 4;
            return true;
        }
        p = body_e;
    }
    return false;
}

static VkShaderModule compile_stage(SglVkDevice *d, SglVkShader *shader, uint32_t stage,
                                    const uint64_t *layouts, size_t layout_count,
                                    const uint8_t *entry, size_t entry_len,
                                    const uint8_t *ov, size_t ov_len,
                                    char *out_entry, size_t out_entry_cap) {
    if (!shader || !entry || !entry_len || entry_len >= out_entry_cap) return VK_NULL_HANDLE;
    memcpy(out_entry, entry, entry_len);
    out_entry[entry_len] = '\0';

    uint32_t *words = NULL;
    size_t word_count = 0;

    if (shader->language == SGL_VK_SPV) {
        if (!extract_embedded_spv(shader->source, shader->length, out_entry, &words, &word_count)) {
            sgl_vk_fail(d, "invalid embedded SPIR-V shader");
            return VK_NULL_HANDLE;
        }
    } else if (shader->language == SGL_VK_SLANG) {
        char *ov_cstr = NULL;
        if (ov && ov_len) {
            ov_cstr = malloc(ov_len + 1);
            if (!ov_cstr) return VK_NULL_HANDLE;
            memcpy(ov_cstr, ov, ov_len);
            ov_cstr[ov_len] = '\0';
        }
        SglSpvResult res = {0};
        uint32_t ok = sgl_slang_to_spv(shader->source, shader->length, stage, out_entry, ov_cstr, &res);
        free(ov_cstr);
        if (!ok) {
            fprintf(stderr, "sgl.vulkan slang error: %s\n", res.error ? res.error : "unknown");
            sgl_spv_free(&res);
            sgl_vk_fail(d, "Slang -> SPIR-V failed");
            return VK_NULL_HANDLE;
        }
        words = res.spv_words;
        word_count = res.spv_len;
        res.spv_words = NULL;
        if (res.entry_name && strlen(res.entry_name) < out_entry_cap)
            strcpy(out_entry, res.entry_name);
        sgl_spv_free(&res);
    } else {
        SglSpvResult res = {0};
        // Ray maps declare unsized WGSL binding arrays, but the descriptor
        // layout provides the actual bounds for this pipeline.
        uint32_t arrays[VK_MAX_GROUPS * VK_MAX_ENTRIES][3];
        size_t array_count = 0;
        for (uint32_t set = 0; set < layout_count; ++set) {
            SglVkLayout *layout = VK_OBJ(SglVkLayout, layouts[set]);
            for (uint32_t i = 0; i < layout->count; ++i) {
                const SglVkEntry *e = &layout->entries[i];
                arrays[array_count][0] = set;
                arrays[array_count][1] = e->binding;
                arrays[array_count][2] = e->array_count;
                ++array_count;
            }
        }
        if (!sgl_wgsl_to_spv_with_layout(shader->source, shader->length, stage, entry, entry_len, ov, ov_len,
                                         arrays, array_count, &res)) {
            fprintf(stderr, "sgl.vulkan wgsl error: %s\n", res.error ? res.error : "unknown");
            sgl_spv_free(&res);
            sgl_vk_fail(d, "WGSL -> SPIR-V failed");
            return VK_NULL_HANDLE;
        }
        words = res.spv_words;
        word_count = res.spv_len;
        res.spv_words = NULL;
        if (res.entry_name && strlen(res.entry_name) < out_entry_cap)
            strcpy(out_entry, res.entry_name);
        sgl_spv_free(&res);
    }

    VkShaderModuleCreateInfo ci = {
        .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = word_count * sizeof(uint32_t),
        .pCode = words,
    };
    VkShaderModule mod = VK_NULL_HANDLE;
    VkResult vr = d->vk.CreateShaderModule(d->device, &ci, NULL, &mod);
    free(words);
    if (vr != VK_SUCCESS) {
        sgl_vk_fail(d, "vkCreateShaderModule failed");
        return VK_NULL_HANDLE;
    }
    return mod;
}

static VkPipelineLayout create_pipeline_layout(SglVkDevice *d, const uint64_t *layouts, size_t count) {
    VkDescriptorSetLayout dsls[VK_MAX_GROUPS];
    for (size_t i = 0; i < count; ++i) {
        SglVkLayout *l = VK_OBJ(SglVkLayout, layouts[i]);
        if (!l) return VK_NULL_HANDLE;
        dsls[i] = l->dsl;
    }
    VkPipelineLayoutCreateInfo plci = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = (uint32_t)count,
        .pSetLayouts = count ? dsls : NULL,
    };
    VkPipelineLayout pl = VK_NULL_HANDLE;
    if (d->vk.CreatePipelineLayout(d->device, &plci, NULL, &pl) != VK_SUCCESS) {
        sgl_vk_fail(d, "vkCreatePipelineLayout failed");
        return VK_NULL_HANDLE;
    }
    return pl;
}

static VkFormat vertex_format(uint32_t f) {
    switch (f) {
        case 1: return VK_FORMAT_R32G32_SFLOAT;
        case 2: return VK_FORMAT_R32G32B32_SFLOAT;
        case 3: return VK_FORMAT_R32G32B32A32_SFLOAT;
        case 4: return VK_FORMAT_R16G16B16A16_UNORM;
        case 5: return VK_FORMAT_R32_SFLOAT;
        case 6: return VK_FORMAT_R32_UINT;
        default: return VK_FORMAT_UNDEFINED;
    }
}

static VkPipelineColorBlendAttachmentState blend_state(uint32_t blend, uint32_t mask) {
    VkPipelineColorBlendAttachmentState s = {
        .colorWriteMask = (VkColorComponentFlags)(mask & 0xfu),
    };
    switch (blend) {
        case 0:
            s.blendEnable = VK_FALSE;
            break;
        case 1: // src alpha, preserve dst alpha
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 2: // additive
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 3: // premultiplied
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 4: // straight alpha
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 5: // src-alpha additive
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 6: // reactive (max)
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.colorBlendOp = VK_BLEND_OP_MAX;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.alphaBlendOp = VK_BLEND_OP_MAX;
            break;
        case 7: // composition
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 8: // additive replace-alpha
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 9: // constant mix
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_CONSTANT_COLOR;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_COLOR;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_CONSTANT_ALPHA;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_ALPHA;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 10: // multiply by src alpha
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        case 11: // constant * src + 0 * dst
            s.blendEnable = VK_TRUE;
            s.srcColorBlendFactor = VK_BLEND_FACTOR_CONSTANT_COLOR;
            s.dstColorBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.colorBlendOp = VK_BLEND_OP_ADD;
            s.srcAlphaBlendFactor = VK_BLEND_FACTOR_CONSTANT_ALPHA;
            s.dstAlphaBlendFactor = VK_BLEND_FACTOR_ZERO;
            s.alphaBlendOp = VK_BLEND_OP_ADD;
            break;
        default:
            break;
    }
    return s;
}

static void destroy_render_pipeline(void *p) {
    SglVkRenderPipeline *rp = (SglVkRenderPipeline *)p;
    SglVkDevice *d = rp->hdr.dev;
    if (rp->pipeline) d->vk.DestroyPipeline(d->device, rp->pipeline, NULL);
    if (rp->layout) d->vk.DestroyPipelineLayout(d->device, rp->layout, NULL);
}

uint64_t sgl_pipeline_3d(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                         const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                         const uint32_t *targets, size_t targets_len, const uint32_t *state, size_t state_len,
                         const uint8_t *ov, size_t ov_len, const uint32_t *attribs, size_t attribs_len) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    SglVkShader *sh = VK_OBJ(SglVkShader, shader);
    if (!d || !sh || !valid_layouts(layouts, layouts_len) ||
        !valid_pipeline(vs_len, fs_len, targets, targets_len, state, state_len, attribs, attribs_len))
        return 0;

    char vs_name[260], fs_name[260];
    VkShaderModule vs_mod = compile_stage(d, sh, 1, layouts, layouts_len, vs, vs_len, ov, ov_len, vs_name, sizeof(vs_name));
    if (!vs_mod) return 0;
    VkShaderModule fs_mod = VK_NULL_HANDLE;
    if (fs_len) {
        fs_mod = compile_stage(d, sh, 2, layouts, layouts_len, fs, fs_len, ov, ov_len, fs_name, sizeof(fs_name));
        if (!fs_mod) {
            d->vk.DestroyShaderModule(d->device, vs_mod, NULL);
            return 0;
        }
    }

    VkPipelineLayout pl = create_pipeline_layout(d, layouts, layouts_len);
    if (!pl) {
        d->vk.DestroyShaderModule(d->device, vs_mod, NULL);
        if (fs_mod) d->vk.DestroyShaderModule(d->device, fs_mod, NULL);
        return 0;
    }

    VkPipelineShaderStageCreateInfo stages[2];
    uint32_t stage_count = 0;
    stages[stage_count++] = (VkPipelineShaderStageCreateInfo){
        .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
        .stage = VK_SHADER_STAGE_VERTEX_BIT,
        .module = vs_mod,
        .pName = vs_name,
    };
    if (fs_mod) {
        stages[stage_count++] = (VkPipelineShaderStageCreateInfo){
            .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = VK_SHADER_STAGE_FRAGMENT_BIT,
            .module = fs_mod,
            .pName = fs_name,
        };
    }

    VkVertexInputBindingDescription vbinds[MAX_SLOTS];
    VkVertexInputAttributeDescription vattrs[MAX_ATTRIBUTES];
    uint32_t vbind_count = 0, vattr_count = 0;
    for (size_t i = 0; i < attribs_len; i += 6) {
        uint32_t slot = attribs[i], stride = attribs[i + 1], step = attribs[i + 2];
        uint32_t loc = attribs[i + 3], off = attribs[i + 4], fmt = attribs[i + 5];
        if (!vbind_count || vbinds[vbind_count - 1].binding != slot) {
            vbinds[vbind_count++] = (VkVertexInputBindingDescription){
                .binding = slot,
                .stride = stride,
                .inputRate = step ? VK_VERTEX_INPUT_RATE_INSTANCE : VK_VERTEX_INPUT_RATE_VERTEX,
            };
        }
        vattrs[vattr_count++] = (VkVertexInputAttributeDescription){
            .location = loc,
            .binding = slot,
            .format = vertex_format(fmt),
            .offset = off,
        };
    }

    VkPipelineVertexInputStateCreateInfo vi = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .vertexBindingDescriptionCount = vbind_count,
        .pVertexBindingDescriptions = vbind_count ? vbinds : NULL,
        .vertexAttributeDescriptionCount = vattr_count,
        .pVertexAttributeDescriptions = vattr_count ? vattrs : NULL,
    };
    VkPipelineInputAssemblyStateCreateInfo ia = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .topology = state[1] ? VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP : VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
    };
    VkPipelineViewportStateCreateInfo vp = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        .viewportCount = 1,
        .scissorCount = 1,
    };

    bool cw = (state[3] & 1u) != 0;
    bool unclipped = (state[3] & 2u) != 0;
    int32_t bias_i = (int32_t)state[7];
    float slope_f = 0.0f;
    memcpy(&slope_f, &state[8], sizeof(slope_f));
    bool has_bias = (bias_i != 0 || slope_f != 0.0f);

    VkPipelineRasterizationStateCreateInfo rs = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .depthClampEnable = (unclipped && d->has_depth_clamp) ? VK_TRUE : VK_FALSE,
        .polygonMode = VK_POLYGON_MODE_FILL,
        .cullMode = state[2] == 1 ? VK_CULL_MODE_FRONT_BIT
                  : state[2] == 2 ? VK_CULL_MODE_BACK_BIT : VK_CULL_MODE_NONE,
        // Vulkan's screen-space area rule matches negative-height Y-up directly.
        .frontFace = cw ? VK_FRONT_FACE_CLOCKWISE : VK_FRONT_FACE_COUNTER_CLOCKWISE,
        .depthBiasEnable = has_bias ? VK_TRUE : VK_FALSE,
        .depthBiasConstantFactor = (float)bias_i,
        .depthBiasSlopeFactor = slope_f,
        .lineWidth = 1.0f,
    };
    VkPipelineMultisampleStateCreateInfo ms = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .rasterizationSamples = state[0] == 4 ? VK_SAMPLE_COUNT_4_BIT : VK_SAMPLE_COUNT_1_BIT,
    };

    uint32_t dfmt_code = state[4];
    VkFormat depth_fmt = (dfmt_code == 6 || dfmt_code == 23) ? sgl_vk_format(dfmt_code) : VK_FORMAT_UNDEFINED;
    VkFormat stencil_fmt = (dfmt_code == 22 || dfmt_code == 23) ? sgl_vk_format(dfmt_code) : VK_FORMAT_UNDEFINED;

    VkStencilOpState sop = {
        .failOp = VK_STENCIL_OP_KEEP,
        .passOp = state[9] == 1 ? VK_STENCIL_OP_REPLACE : VK_STENCIL_OP_KEEP,
        .depthFailOp = VK_STENCIL_OP_KEEP,
        .compareOp = state[9] == 2 ? VK_COMPARE_OP_EQUAL
                   : state[9] == 3 ? VK_COMPARE_OP_NOT_EQUAL : VK_COMPARE_OP_ALWAYS,
        .compareMask = 0xffu,
        .writeMask = state[9] == 1 ? 0xffu : 0u,
    };
    VkPipelineDepthStencilStateCreateInfo ds = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        .depthTestEnable = (depth_fmt != VK_FORMAT_UNDEFINED && state[6] != 0) ? VK_TRUE : VK_FALSE,
        .depthWriteEnable = (depth_fmt != VK_FORMAT_UNDEFINED && state[5] != 0) ? VK_TRUE : VK_FALSE,
        .depthCompareOp = state[6] ? sgl_vk_compare(state[6]) : VK_COMPARE_OP_ALWAYS,
        .stencilTestEnable = state[9] != 0 ? VK_TRUE : VK_FALSE,
        .front = sop,
        .back = sop,
    };

    uint32_t color_count = (uint32_t)(targets_len / 3);
    VkFormat color_fmts[VK_MAX_COLORS];
    VkPipelineColorBlendAttachmentState blends[VK_MAX_COLORS];
    for (uint32_t i = 0; i < color_count; ++i) {
        uint32_t fmt = targets[i * 3];
        uint32_t bl = targets[i * 3 + 1];
        uint32_t mask = targets[i * 3 + 2];
        color_fmts[i] = fmt ? sgl_vk_format(fmt) : VK_FORMAT_UNDEFINED;
        blends[i] = blend_state(bl, mask);
    }
    if (!color_count && d->pad_depth_only) {
        color_count = 1;
        color_fmts[0] = VK_FORMAT_UNDEFINED;
        blends[0] = blend_state(0, 0);
    }
    VkPipelineColorBlendStateCreateInfo cb = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .attachmentCount = color_count,
        .pAttachments = color_count ? blends : NULL,
    };

    VkDynamicState dyn_states[] = {
        VK_DYNAMIC_STATE_VIEWPORT,
        VK_DYNAMIC_STATE_SCISSOR,
        VK_DYNAMIC_STATE_BLEND_CONSTANTS,
        VK_DYNAMIC_STATE_STENCIL_REFERENCE,
    };
    VkPipelineDynamicStateCreateInfo dyn = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .dynamicStateCount = 4,
        .pDynamicStates = dyn_states,
    };

    VkPipelineRenderingCreateInfo rci = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
        .colorAttachmentCount = color_count,
        .pColorAttachmentFormats = color_count ? color_fmts : NULL,
        .depthAttachmentFormat = depth_fmt,
        .stencilAttachmentFormat = stencil_fmt,
    };
    VkGraphicsPipelineCreateInfo gpci = {
        .sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .pNext = &rci,
        .stageCount = stage_count,
        .pStages = stages,
        .pVertexInputState = &vi,
        .pInputAssemblyState = &ia,
        .pViewportState = &vp,
        .pRasterizationState = &rs,
        .pMultisampleState = &ms,
        .pDepthStencilState = &ds,
        .pColorBlendState = &cb,
        .pDynamicState = &dyn,
        .layout = pl,
    };

    VkPipeline pipe = VK_NULL_HANDLE;
    VkResult vr = d->vk.CreateGraphicsPipelines(d->device, d->cache, 1, &gpci, NULL, &pipe);
    d->vk.DestroyShaderModule(d->device, vs_mod, NULL);
    if (fs_mod) d->vk.DestroyShaderModule(d->device, fs_mod, NULL);
    if (vr != VK_SUCCESS) {
        d->vk.DestroyPipelineLayout(d->device, pl, NULL);
        return sgl_vk_fail(d, "vkCreateGraphicsPipelines failed");
    }

    SglVkRenderPipeline *rp = calloc(1, sizeof(*rp));
    if (!rp) {
        d->vk.DestroyPipeline(d->device, pipe, NULL);
        d->vk.DestroyPipelineLayout(d->device, pl, NULL);
        return 0;
    }
    sgl_vk_obj_init(&rp->hdr, 8, d, destroy_render_pipeline);
    rp->layout = pl;
    rp->pipeline = pipe;
    rp->group_count = (uint32_t)layouts_len;
    rp->color_count = color_count;
    rp->has_depth = depth_fmt != VK_FORMAT_UNDEFINED;
    rp->has_stencil = stencil_fmt != VK_FORMAT_UNDEFINED;
    rp->has_bias = has_bias;
    rp->bias_const = (float)bias_i;
    rp->bias_slope = slope_f;
    return VK_HANDLE(rp);
}

uint64_t sgl_pipeline_ex(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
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
    memcpy(&slope_u, &slope, sizeof(slope_u));
    uint32_t state[10] = {
        samples ? samples : 1u, 0, 0, 0,
        depth ? 6u : 0u, depth >= 2 ? 1u : 0u, depth ? 1u : 0u,
        depth == 3 ? 1u : 0u, slope_u, 0,
    };
    return sgl_pipeline_3d(d, sh, ls, lc, vs, vs_len, fs, fs_len, t3d, tw, state, 10, ov, ov_len, attribs, count);
}

uint64_t sgl_pipeline(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                      const uint8_t *vs, size_t vs_len, const uint8_t *fs, size_t fs_len,
                      uint32_t format, uint32_t samples, uint32_t depth, uint32_t blend,
                      const uint8_t *override_name, size_t name_len, const uint32_t *attribs, size_t count) {
    uint32_t target[3] = {format, blend, 15u};
    char ov[260];
    size_t ov_len = 0;
    if (override_name && name_len && name_len < 250) {
        memcpy(ov, override_name, name_len);
        ov[name_len] = '=';
        ov[name_len + 1] = '1';
        ov_len = name_len + 2;
    }
    return sgl_pipeline_ex(d, sh, l0, l1, vs, vs_len, fs, fs_len,
                           format ? target : NULL, format ? 3 : 0,
                           samples, depth, (const uint8_t *)ov, ov_len, attribs, count);
}

static void destroy_compute_pipeline(void *p) {
    SglVkComputePipeline *cp = (SglVkComputePipeline *)p;
    SglVkDevice *d = cp->hdr.dev;
    if (cp->pipeline) d->vk.DestroyPipeline(d->device, cp->pipeline, NULL);
    if (cp->layout) d->vk.DestroyPipelineLayout(d->device, cp->layout, NULL);
}

uint64_t sgl_compute_pipeline_ex(uint64_t device, uint64_t shader, const uint64_t *layouts, size_t layouts_len,
                                 const uint8_t *entry, size_t entry_len, const uint8_t *ov, size_t ov_len) {
    SglVkDevice *d = VK_OBJ(SglVkDevice, device);
    SglVkShader *sh = VK_OBJ(SglVkShader, shader);
    if (!d || !sh || !valid_layouts(layouts, layouts_len) || !entry || !entry_len) return 0;

    char cs_name[260];
    VkShaderModule mod = compile_stage(d, sh, 4, layouts, layouts_len, entry, entry_len, ov, ov_len, cs_name, sizeof(cs_name));
    if (!mod) return 0;
    VkPipelineLayout pl = create_pipeline_layout(d, layouts, layouts_len);
    if (!pl) {
        d->vk.DestroyShaderModule(d->device, mod, NULL);
        return 0;
    }

    VkComputePipelineCreateInfo cpci = {
        .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .stage = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = VK_SHADER_STAGE_COMPUTE_BIT,
            .module = mod,
            .pName = cs_name,
        },
        .layout = pl,
    };
    VkPipeline pipe = VK_NULL_HANDLE;
    VkResult vr = d->vk.CreateComputePipelines(d->device, d->cache, 1, &cpci, NULL, &pipe);
    d->vk.DestroyShaderModule(d->device, mod, NULL);
    if (vr != VK_SUCCESS) {
        d->vk.DestroyPipelineLayout(d->device, pl, NULL);
        return sgl_vk_fail(d, "vkCreateComputePipelines failed");
    }

    SglVkComputePipeline *cp = calloc(1, sizeof(*cp));
    if (!cp) {
        d->vk.DestroyPipeline(d->device, pipe, NULL);
        d->vk.DestroyPipelineLayout(d->device, pl, NULL);
        return 0;
    }
    sgl_vk_obj_init(&cp->hdr, 9, d, destroy_compute_pipeline);
    cp->layout = pl;
    cp->pipeline = pipe;
    cp->group_count = (uint32_t)layouts_len;
    return VK_HANDLE(cp);
}

uint64_t sgl_compute_pipeline(uint64_t d, uint64_t sh, uint64_t l0, uint64_t l1,
                              const uint8_t *entry, size_t entry_len, const uint8_t *ov, size_t ov_len) {
    uint64_t ls[2];
    size_t lc = 0;
    if (l0) ls[lc++] = l0;
    if (l1) ls[lc++] = l1;
    return sgl_compute_pipeline_ex(d, sh, ls, lc, entry, entry_len, ov, ov_len);
}
