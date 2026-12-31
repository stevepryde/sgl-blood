// SPDX-License-Identifier: MIT OR Apache-2.0
// Direct Vulkan 1.3 command recording: barriers, transfers, dynamic rendering, compute, indirect draws.
#include "vk_internal.h"

void sgl_vk_encoder_ref(SglVkEncoder *enc, void *obj) {
    if (!enc || !obj) return;
    if (enc->ref_count == enc->ref_cap) {
        size_t ncap = enc->ref_cap ? enc->ref_cap * 2 : 64;
        SglVkObj **nr = realloc(enc->refs, ncap * sizeof(*nr));
        if (!nr) return;
        enc->refs = nr;
        enc->ref_cap = ncap;
    }
    sgl_vk_retain_obj(obj);
    enc->refs[enc->ref_count++] = (SglVkObj *)obj;
}

void sgl_vk_memory_barrier(SglVkDevice *dev, VkCommandBuffer cmd) {
    VkMemoryBarrier2 mb = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
        .srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        .srcAccessMask = VK_ACCESS_2_MEMORY_WRITE_BIT,
        .dstStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        .dstAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT,
    };
    VkDependencyInfo dep = {
        .sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .memoryBarrierCount = 1,
        .pMemoryBarriers = &mb,
    };
    dev->vk.CmdPipelineBarrier2(cmd, &dep);
}

static void transition_range(SglVkDevice *dev, VkCommandBuffer cmd, SglVkTexture *tex,
                             VkImageLayout src, VkImageLayout dst, VkImageSubresourceRange range) {
    // Equal layouts still synchronize accesses, e.g. a copy within a GENERAL mip.
    VkImageMemoryBarrier2 b = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
        .srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        .srcAccessMask = VK_ACCESS_2_MEMORY_WRITE_BIT | VK_ACCESS_2_MEMORY_READ_BIT,
        .dstStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        .dstAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT,
        .oldLayout = src,
        .newLayout = dst,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = tex->image,
        .subresourceRange = range,
    };
    VkDependencyInfo dep = {
        .sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .imageMemoryBarrierCount = 1,
        .pImageMemoryBarriers = &b,
    };
    dev->vk.CmdPipelineBarrier2(cmd, &dep);
}

void sgl_vk_transition_image(SglVkDevice *dev, VkCommandBuffer cmd, SglVkTexture *tex,
                             VkImageLayout src, VkImageLayout dst) {
    transition_range(dev, cmd, tex, src, dst,
                     (VkImageSubresourceRange){tex->full_aspect, 0, tex->mips, 0, tex->layers});
}

void sgl_copy_buffer(uint64_t enc_h, uint64_t src_h, uint64_t src_off, uint64_t dst_h, uint64_t dst_off, uint64_t size) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, enc_h);
    SglVkBuffer *src = VK_OBJ(SglVkBuffer, src_h);
    SglVkBuffer *dst = VK_OBJ(SglVkBuffer, dst_h);
    if (!enc || !src || !dst || !size) return;
    if (src_off > src->size || size > src->size - src_off || dst_off > dst->size || size > dst->size - dst_off) return;
    sgl_vk_memory_barrier(enc->dev, enc->cmd);
    VkBufferCopy r = {.srcOffset = src_off, .dstOffset = dst_off, .size = size};
    enc->dev->vk.CmdCopyBuffer(enc->cmd, src->buffer, dst->buffer, 1, &r);
    sgl_vk_memory_barrier(enc->dev, enc->cmd);
    sgl_vk_encoder_ref(enc, src);
    sgl_vk_encoder_ref(enc, dst);
}

void sgl_clear_buffer(uint64_t enc_h, uint64_t buf_h, uint64_t offset, uint64_t size) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, enc_h);
    SglVkBuffer *b = VK_OBJ(SglVkBuffer, buf_h);
    if (!enc || !b || offset >= b->size || !size) return;
    if (size == UINT64_MAX) size = b->size - offset;
    if (size > b->size - offset) return;
    sgl_vk_memory_barrier(enc->dev, enc->cmd);
    enc->dev->vk.CmdFillBuffer(enc->cmd, b->buffer, offset, size, 0);
    sgl_vk_memory_barrier(enc->dev, enc->cmd);
    sgl_vk_encoder_ref(enc, b);
}

static void copy_texture_at(uint64_t enc_h, uint64_t src_h, uint32_t sm, uint32_t sl,
                      uint64_t dst_h, uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers,
                      uint32_t sx, uint32_t sy, uint32_t dx, uint32_t dy) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, enc_h);
    SglVkTexture *src = VK_OBJ(SglVkTexture, src_h);
    SglVkTexture *dst = VK_OBJ(SglVkTexture, dst_h);
    if (!enc || !src || !dst || !w || !h || !layers) return;
    bool same_mip = src == dst && sm == dm;
    if (same_mip && (sl < dl ? dl - sl : sl - dl) < layers) return;
    VkImageCopy region = {
        .srcSubresource = {src->full_aspect, sm, src->is_3d ? 0 : sl, src->is_3d ? 1 : layers},
        .srcOffset = {(int32_t)sx, (int32_t)sy, src->is_3d ? (int32_t)sl : 0},
        .dstSubresource = {dst->full_aspect, dm, dst->is_3d ? 0 : dl, dst->is_3d ? 1 : layers},
        .dstOffset = {(int32_t)dx, (int32_t)dy, dst->is_3d ? (int32_t)dl : 0},
        .extent = {w, h, (src->is_3d || dst->is_3d) ? layers : 1},
    };
    VkImageSubresourceRange from = {src->full_aspect, sm, 1, region.srcSubresource.baseArrayLayer,
                                    region.srcSubresource.layerCount};
    VkImageSubresourceRange to = {dst->full_aspect, dm, 1, region.dstSubresource.baseArrayLayer,
                                  region.dstSubresource.layerCount};
    // Depth slices of one 3D mip share a single Vulkan subresource and layout.
    bool shared = same_mip && src->is_3d;
    VkImageLayout read = shared ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    VkImageLayout write = shared ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    transition_range(enc->dev, enc->cmd, src, src->layout, read, from);
    if (!shared) transition_range(enc->dev, enc->cmd, dst, dst->layout, write, to);
    enc->dev->vk.CmdCopyImage(enc->cmd, src->image, read, dst->image, write, 1, &region);
    transition_range(enc->dev, enc->cmd, src, read, src->layout, from);
    if (!shared) transition_range(enc->dev, enc->cmd, dst, write, dst->layout, to);
    sgl_vk_encoder_ref(enc, src);
    sgl_vk_encoder_ref(enc, dst);
}

void sgl_copy_texture(uint64_t enc_h, uint64_t src_h, uint32_t sm, uint32_t sl,
                      uint64_t dst_h, uint32_t dm, uint32_t dl, uint32_t w, uint32_t h, uint32_t layers) {
    copy_texture_at(enc_h, src_h, sm, sl, dst_h, dm, dl, w, h, layers, 0, 0, 0, 0);
}

void sgl_copy_texture_region(uint64_t encoder, uint64_t src, uint64_t dst, uint32_t mip, uint32_t sx, uint32_t sy,
                             uint32_t dx, uint32_t dy, uint32_t w, uint32_t h) {
    copy_texture_at(encoder, src, mip, 0, dst, mip, 0, w, h, 1, sx, sy, dx, dy);
}

void sgl_copy_texture_to_buffer(uint64_t enc_h, uint64_t src_h, uint32_t mip, uint32_t layer,
                                uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                uint64_t dst_h, uint64_t offset, uint32_t pitch, uint32_t rows) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, enc_h);
    SglVkTexture *t = VK_OBJ(SglVkTexture, src_h);
    SglVkBuffer *b = VK_OBJ(SglVkBuffer, dst_h);
    if (!enc || !t || !b || !w || !h || mip >= t->mips) return;
    // D32 uses the same single depth aspect for the layout barriers and copy.
    if (t->samples != 1 || (t->full_aspect & VK_IMAGE_ASPECT_STENCIL_BIT)) return;
    uint32_t mw = t->width >> mip; if (!mw) mw = 1;
    uint32_t mh = t->height >> mip; if (!mh) mh = 1;
    uint32_t block = t->format >= 24 ? 4u : 1u;
    if (x >= mw || y >= mh || (x % block) || (y % block) ||
        w > mw - x + block - 1 || h > mh - y + block - 1) return;
    uint32_t cw = w < (mw - x) ? w : (mw - x);
    uint32_t ch = h < (mh - y) ? h : (mh - y);
    uint32_t bpp = sgl_vk_format_bytes(t->format);
    uint32_t row_texels = (pitch / bpp) * block;
    sgl_vk_transition_image(enc->dev, enc->cmd, t, t->layout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
    VkBufferImageCopy region = {
        .bufferOffset = offset,
        .bufferRowLength = row_texels,
        .bufferImageHeight = rows ? rows * block : 0,
        .imageSubresource = {
            .aspectMask = t->full_aspect,
            .mipLevel = mip,
            .baseArrayLayer = t->is_3d ? 0 : layer,
            .layerCount = 1,
        },
        .imageOffset = {(int32_t)x, (int32_t)y, t->is_3d ? (int32_t)layer : 0},
        .imageExtent = {cw, ch, 1},
    };
    enc->dev->vk.CmdCopyImageToBuffer(enc->cmd, t->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                                      b->buffer, 1, &region);
    sgl_vk_transition_image(enc->dev, enc->cmd, t, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, t->layout);
    sgl_vk_memory_barrier(enc->dev, enc->cmd);
    sgl_vk_encoder_ref(enc, t);
    sgl_vk_encoder_ref(enc, b);
}

static void write_timestamp(SglVkDevice *d, VkCommandBuffer cmd, VkQueryPool pool, uint32_t idx,
                            VkPipelineStageFlags2 stage) {
    if (!pool || idx == UINT32_MAX) return;
    d->vk.CmdResetQueryPool(cmd, pool, idx, 1);
    d->vk.CmdWriteTimestamp2(cmd, stage, pool, idx);
}

// Bloom samples one mip while rendering another. Transition only the view's
// subresources and restore them before the next pass on this encoder.
static void transition_view(SglVkEncoder *enc, SglVkView *v, VkImageLayout src, VkImageLayout dst) {
    VkImageSubresourceRange range = {v->texture->full_aspect, v->base_mip, v->mips, v->base_layer, v->layers};
    transition_range(enc->dev, enc->cmd, v->texture, src, dst, range);
}

static void attach(SglVkEncoder *enc, SglVkView *v, VkImageLayout layout) {
    sgl_vk_encoder_ref(enc, v);
    if (!v->texture->owned_image || v->texture->layout == layout) return;
    transition_view(enc, v, v->texture->layout, layout);
    uint32_t i = enc->pass.attachment_count++;
    enc->pass.attachments[i] = v;
    enc->pass.attachment_layouts[i] = layout;
}

uint64_t sgl_begin_render_3d(uint64_t enc_h, const uint64_t *views, size_t n,
                             const uint64_t *resolves, size_t rn,
                             const uint32_t *ops, size_t on, const float *clears, size_t cn,
                             uint64_t depth_h, const uint32_t *z, size_t zn,
                             float depth_clear, uint32_t stencil_clear,
                             uint64_t query, uint32_t start, uint32_t end) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, enc_h);
    if (!enc || enc->pass.active ||
        !valid_pass(views, n, rn, ops, on, cn, depth_h, z, zn, depth_clear))
        return 0;

    VkRenderingAttachmentInfo colors[VK_MAX_COLORS];
    uint32_t pw = 0, ph = 0;
    enc->pass = (SglVkPass){.enc = enc};

    for (size_t i = 0; i < n; ++i) {
        colors[i] = (VkRenderingAttachmentInfo){.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
        if (!views[i]) continue;
        SglVkView *v = VK_OBJ(SglVkView, views[i]);
        if (!v) return 0;
        if (!pw) {
            pw = v->texture->width >> v->base_mip; if (!pw) pw = 1;
            ph = v->texture->height >> v->base_mip; if (!ph) ph = 1;
        }
        attach(enc, v, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);

        colors[i].imageView = v->view;
        colors[i].imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        colors[i].loadOp = ops[i * 2] ? VK_ATTACHMENT_LOAD_OP_LOAD : VK_ATTACHMENT_LOAD_OP_CLEAR;
        colors[i].storeOp = ops[i * 2 + 1] ? VK_ATTACHMENT_STORE_OP_STORE : VK_ATTACHMENT_STORE_OP_DONT_CARE;
        colors[i].clearValue.color.float32[0] = clears[i * 4];
        colors[i].clearValue.color.float32[1] = clears[i * 4 + 1];
        colors[i].clearValue.color.float32[2] = clears[i * 4 + 2];
        colors[i].clearValue.color.float32[3] = clears[i * 4 + 3];

        if (rn && resolves[i]) {
            SglVkView *rv = VK_OBJ(SglVkView, resolves[i]);
            if (rv) {
                attach(enc, rv, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
                colors[i].resolveMode = VK_RESOLVE_MODE_AVERAGE_BIT;
                colors[i].resolveImageView = rv->view;
                colors[i].resolveImageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
            }
        }
    }

    VkRenderingAttachmentInfo depth_att = {.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
    VkRenderingAttachmentInfo stencil_att = {.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
    bool has_depth = false, has_stencil = false;
    if (depth_h) {
        SglVkView *dv = VK_OBJ(SglVkView, depth_h);
        if (!dv) return 0;
        if (!pw) {
            pw = dv->texture->width >> dv->base_mip; if (!pw) pw = 1;
            ph = dv->texture->height >> dv->base_mip; if (!ph) ph = 1;
        }
        bool d_ro = z[2] != 0;
        bool s_ro = (zn == 6) ? (z[5] != 0) : d_ro;
        VkImageLayout dlay = (d_ro && s_ro)
            ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL
            : VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
        attach(enc, dv, dlay);

        if (dv->vk_aspect & VK_IMAGE_ASPECT_DEPTH_BIT) {
            has_depth = true;
            depth_att.imageView = dv->view;
            depth_att.imageLayout = dlay;
            depth_att.loadOp = (d_ro || z[0]) ? VK_ATTACHMENT_LOAD_OP_LOAD : VK_ATTACHMENT_LOAD_OP_CLEAR;
            depth_att.storeOp = (d_ro || z[1]) ? VK_ATTACHMENT_STORE_OP_STORE : VK_ATTACHMENT_STORE_OP_DONT_CARE;
            depth_att.clearValue.depthStencil.depth = depth_clear;
        }
        if (dv->vk_aspect & VK_IMAGE_ASPECT_STENCIL_BIT) {
            const uint32_t *sz = (zn == 6) ? (z + 3) : z;
            has_stencil = true;
            stencil_att.imageView = dv->view;
            stencil_att.imageLayout = dlay;
            stencil_att.loadOp = (s_ro || sz[0]) ? VK_ATTACHMENT_LOAD_OP_LOAD : VK_ATTACHMENT_LOAD_OP_CLEAR;
            stencil_att.storeOp = (s_ro || sz[1]) ? VK_ATTACHMENT_STORE_OP_STORE : VK_ATTACHMENT_STORE_OP_DONT_CARE;
            stencil_att.clearValue.depthStencil.stencil = stencil_clear;
        }
    }

    VkQueryPool qpool = (VkQueryPool)(uintptr_t)query;
    write_timestamp(enc->dev, enc->cmd, qpool, start, VK_PIPELINE_STAGE_2_TOP_OF_PIPE_BIT);

    if (!n && enc->dev->pad_depth_only) {
        // Match the unused pipeline slot without allocating an image.
        n = 1;
        colors[0] = (VkRenderingAttachmentInfo){.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
    }
    VkRenderingInfo ri = {
        .sType = VK_STRUCTURE_TYPE_RENDERING_INFO,
        .renderArea = {{0, 0}, {pw, ph}},
        .layerCount = 1,
        .colorAttachmentCount = (uint32_t)n,
        .pColorAttachments = n ? colors : NULL,
        .pDepthAttachment = has_depth ? &depth_att : NULL,
        .pStencilAttachment = has_stencil ? &stencil_att : NULL,
    };
    enc->dev->vk.CmdBeginRendering(enc->cmd, &ri);

    // Default WebGPU-compatible Y-up viewport & full scissor.
    VkViewport vp = {0.0f, (float)ph, (float)pw, -(float)ph, 0.0f, 1.0f};
    VkRect2D sc = {{0, 0}, {pw, ph}};
    enc->dev->vk.CmdSetViewport(enc->cmd, 0, 1, &vp);
    enc->dev->vk.CmdSetScissor(enc->cmd, 0, 1, &sc);

    enc->pass.active = true;
    enc->pass.width = pw;
    enc->pass.height = ph;
    enc->pass.query_pool = qpool;
    enc->pass.query_end = end;
    return VK_HANDLE(&enc->pass);
}

uint64_t sgl_begin(uint64_t enc, uint64_t color, uint64_t depth, uint64_t resolve,
                   uint32_t load, uint32_t store, uint64_t query, uint32_t start, uint32_t end) {
    uint32_t ops[2] = {load, store};
    float clears[4] = {0, 0, 0, 1};
    uint32_t zops[3] = {load, store, 0};
    return sgl_begin_render_3d(enc, color ? &color : NULL, color ? 1 : 0,
                               resolve ? &resolve : NULL, resolve ? 1 : 0,
                               color ? ops : NULL, color ? 2 : 0,
                               color ? clears : NULL, color ? 4 : 0,
                               depth, depth ? zops : NULL, depth ? 3 : 0, 1.0f, 0,
                               query, start, end);
}

uint64_t sgl_begin_mrt(uint64_t enc, const uint64_t *views, size_t count,
                       const uint32_t *ops, size_t op_count, const float *clears, size_t clear_count,
                       uint64_t depth, uint32_t depth_load, uint32_t depth_store) {
    uint32_t zops[3] = {depth_load, depth_store, 0};
    return sgl_begin_render_3d(enc, views, count, NULL, 0, ops, op_count, clears, clear_count,
                               depth, depth ? zops : NULL, depth ? 3 : 0, 1.0f, 0, 0, UINT32_MAX, UINT32_MAX);
}

void sgl_set_viewport(uint64_t p, float x, float y, float w, float h, float min_d, float max_d) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute) return;
    VkViewport vp = {x, y + h, w, -h, min_d, max_d};
    pass->enc->dev->vk.CmdSetViewport(pass->enc->cmd, 0, 1, &vp);
}

void sgl_set_scissor(uint64_t p, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute) return;
    VkRect2D sc = {{(int32_t)x, (int32_t)y}, {w, h}};
    pass->enc->dev->vk.CmdSetScissor(pass->enc->cmd, 0, 1, &sc);
}

void sgl_set_stencil_ref(uint64_t p, uint32_t ref) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute) return;
    pass->enc->dev->vk.CmdSetStencilReference(pass->enc->cmd, VK_STENCIL_FACE_FRONT_AND_BACK, ref);
}

void sgl_set_blend_constant(uint64_t p, float r, float g, float b, float a) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute) return;
    float c[4] = {r, g, b, a};
    pass->enc->dev->vk.CmdSetBlendConstants(pass->enc->cmd, c);
}

void sgl_set_pipeline(uint64_t p, uint64_t pipe_h) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkRenderPipeline *rp = VK_OBJ(SglVkRenderPipeline, pipe_h);
    if (!pass || !pass->active || pass->is_compute || !rp) return;
    pass->rpipe = rp;
    pass->dirty_groups = 0xfu;
    pass->enc->dev->vk.CmdBindPipeline(pass->enc->cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, rp->pipeline);
    sgl_vk_encoder_ref(pass->enc, rp);
}

void sgl_set_group_dynamic(uint64_t p, uint32_t slot, uint64_t g_h, const uint32_t *offsets, size_t count) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkGroup *g = VK_OBJ(SglVkGroup, g_h);
    if (!pass || !pass->active || slot >= VK_MAX_GROUPS || !g || count > VK_MAX_ENTRIES) return;
    pass->groups[slot] = g;
    pass->dyn_counts[slot] = (uint32_t)count;
    if (count && offsets) memcpy(pass->dyn_offsets[slot], offsets, count * sizeof(uint32_t));
    pass->dirty_groups |= (uint8_t)(1u << slot);
    sgl_vk_encoder_ref(pass->enc, g);
}

void sgl_set_group(uint64_t p, uint32_t slot, uint64_t g) { sgl_set_group_dynamic(p, slot, g, NULL, 0); }

static void flush_groups(SglVkPass *pass) {
    VkPipelineLayout pl = pass->is_compute ? (pass->cpipe ? pass->cpipe->layout : VK_NULL_HANDLE)
                                           : (pass->rpipe ? pass->rpipe->layout : VK_NULL_HANDLE);
    if (!pl || !pass->dirty_groups) return;
    VkPipelineBindPoint bp = pass->is_compute ? VK_PIPELINE_BIND_POINT_COMPUTE : VK_PIPELINE_BIND_POINT_GRAPHICS;
    // A pipeline switch can leave groups cached above the new layout's last set.
    uint32_t count = pass->is_compute ? pass->cpipe->group_count : pass->rpipe->group_count;
    for (uint32_t s = 0; s < count; ++s) {
        if (!(pass->dirty_groups & (1u << s)) || !pass->groups[s]) continue;
        SglVkGroup *g = pass->groups[s];
        pass->enc->dev->vk.CmdBindDescriptorSets(
            pass->enc->cmd, bp, pl, s, 1, &g->set, pass->dyn_counts[s],
            pass->dyn_counts[s] ? pass->dyn_offsets[s] : NULL);
    }
    pass->dirty_groups = 0;
}

void sgl_vertex_ex(uint64_t p, uint32_t slot, uint64_t buf_h, uint64_t offset, uint64_t size) {
    (void)size;
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkBuffer *b = VK_OBJ(SglVkBuffer, buf_h);
    if (!pass || !pass->active || pass->is_compute || !b || slot >= MAX_SLOTS) return;
    pass->enc->dev->vk.CmdBindVertexBuffers(pass->enc->cmd, slot, 1, &b->buffer, &offset);
    sgl_vk_encoder_ref(pass->enc, b);
}

void sgl_vertex(uint64_t p, uint32_t slot, uint64_t buf_h) { sgl_vertex_ex(p, slot, buf_h, 0, 0); }

void sgl_index_ex(uint64_t p, uint64_t buf_h, uint64_t offset, uint64_t size, uint32_t u32_indices) {
    (void)size;
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkBuffer *b = VK_OBJ(SglVkBuffer, buf_h);
    if (!pass || !pass->active || pass->is_compute || !b) return;
    pass->enc->dev->vk.CmdBindIndexBuffer(pass->enc->cmd, b->buffer, offset,
                                          u32_indices ? VK_INDEX_TYPE_UINT32 : VK_INDEX_TYPE_UINT16);
    sgl_vk_encoder_ref(pass->enc, b);
}

void sgl_index(uint64_t p, uint64_t buf_h) { sgl_index_ex(p, buf_h, 0, 0, 1); }

void sgl_draw_vertices(uint64_t p, uint32_t first, uint32_t count) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe) return;
    flush_groups(pass);
    pass->enc->dev->vk.CmdDraw(pass->enc->cmd, count, 1, first, 0);
}

void sgl_draw(uint64_t p, uint32_t indexed, uint32_t count, uint32_t instances, uint32_t first_instance) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe) return;
    flush_groups(pass);
    if (indexed) pass->enc->dev->vk.CmdDrawIndexed(pass->enc->cmd, count, instances, 0, 0, first_instance);
    else pass->enc->dev->vk.CmdDraw(pass->enc->cmd, count, instances, 0, first_instance);
}

void sgl_draw_indexed(uint64_t p, uint32_t count, uint32_t instances, uint32_t first_index,
                      int32_t base_vertex, uint32_t first_instance) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe) return;
    flush_groups(pass);
    pass->enc->dev->vk.CmdDrawIndexed(pass->enc->cmd, count, instances, first_index, base_vertex, first_instance);
}

void sgl_draw_indirect(uint64_t p, uint64_t buf_h, uint64_t offset) {
    sgl_multi_draw_indirect(p, buf_h, offset, 1);
}

void sgl_draw_indexed_indirect(uint64_t p, uint64_t buf_h, uint64_t offset) {
    sgl_multi_draw_indexed_indirect(p, buf_h, offset, 1);
}

void sgl_multi_draw_indirect(uint64_t p, uint64_t buf_h, uint64_t offset, uint32_t count) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkBuffer *b = VK_OBJ(SglVkBuffer, buf_h);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe || !b || !count) return;
    flush_groups(pass);
    pass->enc->dev->vk.CmdDrawIndirect(pass->enc->cmd, b->buffer, offset, count, 16);
    sgl_vk_encoder_ref(pass->enc, b);
}

void sgl_multi_draw_indexed_indirect(uint64_t p, uint64_t buf_h, uint64_t offset, uint32_t count) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkBuffer *b = VK_OBJ(SglVkBuffer, buf_h);
    if (!pass || !pass->active || pass->is_compute || !pass->rpipe || !b || !count) return;
    flush_groups(pass);
    pass->enc->dev->vk.CmdDrawIndexedIndirect(pass->enc->cmd, b->buffer, offset, count, 20);
    sgl_vk_encoder_ref(pass->enc, b);
}

void sgl_end(uint64_t p) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || pass->is_compute) return;
    SglVkEncoder *enc = pass->enc;
    enc->dev->vk.CmdEndRendering(enc->cmd);
    write_timestamp(enc->dev, enc->cmd, pass->query_pool, pass->query_end, VK_PIPELINE_STAGE_2_BOTTOM_OF_PIPE_BIT);
    for (uint32_t i = 0; i < pass->attachment_count; ++i) {
        SglVkView *v = pass->attachments[i];
        transition_view(enc, v, pass->attachment_layouts[i], v->texture->layout);
    }
    sgl_vk_memory_barrier(enc->dev, enc->cmd);
    pass->active = false;
}

uint64_t sgl_begin_compute(uint64_t enc_h, uint64_t query, uint32_t start, uint32_t end) {
    SglVkEncoder *enc = VK_OBJ(SglVkEncoder, enc_h);
    if (!enc || enc->pass.active) return 0;
    VkQueryPool qpool = (VkQueryPool)(uintptr_t)query;
    write_timestamp(enc->dev, enc->cmd, qpool, start, VK_PIPELINE_STAGE_2_TOP_OF_PIPE_BIT);
    enc->pass = (SglVkPass){
        .enc = enc,
        .is_compute = true,
        .active = true,
        .query_pool = qpool,
        .query_end = end,
    };
    return VK_HANDLE(&enc->pass);
}

void sgl_set_compute_pipeline(uint64_t p, uint64_t pipe_h) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkComputePipeline *cp = VK_OBJ(SglVkComputePipeline, pipe_h);
    if (!pass || !pass->active || !pass->is_compute || !cp) return;
    pass->cpipe = cp;
    pass->dirty_groups = 0xfu;
    pass->enc->dev->vk.CmdBindPipeline(pass->enc->cmd, VK_PIPELINE_BIND_POINT_COMPUTE, cp->pipeline);
    sgl_vk_encoder_ref(pass->enc, cp);
}

void sgl_set_compute_group(uint64_t p, uint32_t slot, uint64_t g) { sgl_set_group_dynamic(p, slot, g, NULL, 0); }
void sgl_set_compute_group_dynamic(uint64_t p, uint32_t slot, uint64_t g, const uint32_t *off, size_t count) {
    sgl_set_group_dynamic(p, slot, g, off, count);
}

void sgl_dispatch(uint64_t p, uint32_t x, uint32_t y, uint32_t z) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || !pass->is_compute || !pass->cpipe) return;
    flush_groups(pass);
    pass->enc->dev->vk.CmdDispatch(pass->enc->cmd, x, y, z);
    sgl_vk_memory_barrier(pass->enc->dev, pass->enc->cmd);
}

void sgl_dispatch_indirect(uint64_t p, uint64_t buf_h, uint64_t offset) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    SglVkBuffer *b = VK_OBJ(SglVkBuffer, buf_h);
    if (!pass || !pass->active || !pass->is_compute || !pass->cpipe || !b) return;
    flush_groups(pass);
    pass->enc->dev->vk.CmdDispatchIndirect(pass->enc->cmd, b->buffer, offset);
    sgl_vk_memory_barrier(pass->enc->dev, pass->enc->cmd);
    sgl_vk_encoder_ref(pass->enc, b);
}

void sgl_end_compute(uint64_t p) {
    SglVkPass *pass = VK_OBJ(SglVkPass, p);
    if (!pass || !pass->active || !pass->is_compute) return;
    SglVkEncoder *enc = pass->enc;
    write_timestamp(enc->dev, enc->cmd, pass->query_pool, pass->query_end, VK_PIPELINE_STAGE_2_BOTTOM_OF_PIPE_BIT);
    sgl_vk_memory_barrier(enc->dev, enc->cmd);
    pass->active = false;
}
