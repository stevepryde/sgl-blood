// SPDX-License-Identifier: MIT OR Apache-2.0
// Browser side of driver.h. Create one bridge per Wasm instance. Supply a getter
// for its exported memory, and instantiate the module with { env: bridge.env }.
// The host uses hold(object) to lend a WebGPU object to Blood and release(id)
// when the loan ends. The host owns submission, error scopes and presentation.
const formats = [null, "rgba8unorm", "rgba8unorm-srgb", "bgra8unorm", "bgra8unorm-srgb",
  "rgba16float", "depth32float", "r8unorm", "rg8uint", "r16float", "r32float",
  "rg16float", "rg32float", "rgba32float", "r32uint", "rg8unorm", "r16uint", "r8uint"];
const texelBytes = [0, 4, 4, 4, 4, 8, 4, 1, 2, 2, 4, 4, 8, 16, 4, 2, 2, 1];
const limits = ["maxTextureDimension2D", "maxBufferSize", "maxStorageBufferBindingSize"];
const attributes = [null, "float32x2", "float32x3", "float32x4", "unorm16x4"];
const bindings = [
  null,
  { buffer: { type: "uniform" } },
  { buffer: { type: "read-only-storage" } },
  { sampler: { type: "filtering" } },
  { sampler: { type: "comparison" } },
  { texture: { sampleType: "float" } },
  { texture: { sampleType: "float", viewDimension: "2d-array" } },
  { texture: { sampleType: "depth", viewDimension: "2d-array" } },
  { buffer: { type: "storage" } },
  { sampler: { type: "non-filtering" } },
  { texture: { sampleType: "unfilterable-float" } },
  { texture: { sampleType: "depth" } },
  { texture: { sampleType: "uint" } },
];
const add = { srcFactor: "one", dstFactor: "one" };
const over = { srcFactor: "one", dstFactor: "one-minus-src-alpha" };
const blends = [
  undefined,
  {
    color: { srcFactor: "src-alpha", dstFactor: "one-minus-src-alpha" },
    alpha: { srcFactor: "zero", dstFactor: "one" },
  },
  { color: add, alpha: add },
  { color: over, alpha: over },
];

export function webGPU(memory) {
  // Reuse handle slots and their i64 values even for short-lived render passes.
  const slots = [null];
  const free = [];
  function hold(value) {
    let slot = free.pop();
    if (!slot) {
      slot = { id: BigInt(slots.length), refs: 0, value: null };
      slots.push(slot);
    }
    slot.value = value;
    slot.refs = 1;
    return slot.id;
  }
  function release(id) {
    const slot = slots[Number(id)];
    if (--slot.refs === 0) {
      // A group or recorded command may still own this resource. Explicit
      // destroy() here would invalidate other live WebGPU objects.
      slot.value = null;
      free.push(slot);
    }
  }
  const get = id => slots[Number(id)].value;
  const decoder = new TextDecoder();
  const text = (ptr, length) => decoder.decode(new Uint8Array(memory().buffer, ptr >>> 0, length));
  const words = (ptr, count) => new Uint32Array(memory().buffer, ptr >>> 0, count);

  // beginRenderPass consumes its descriptor synchronously. Reuse it across
  // passes without holding on to old attachments after a resize.
  const color = { clearValue: { r: 0, g: 0, b: 0, a: 0 } };
  const depth = { depthClearValue: 1 };
  const stamps = {};
  const passDesc = { colorAttachments: [color] };

  const decimalNumber = /^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/;

  function pipeline(device, shader, layout0, layout1, vs, vsLen, fs, fsLen,
                    targets, count, z, constants, ptr, wordCount) {
    if (wordCount % 6 || wordCount / 6 > 16) return 0n;
    const buffers = [];
    let slots = 0;
    const data = wordCount ? words(ptr, wordCount) : [];
    for (let i = 0; i < wordCount; i += 6) {
      const slot = data[i];
      const format = attributes[data[i + 5]];
      if (slot >= 8 || slot > slots || (slots > 0 && slot < slots - 1) || !format) return 0n;
      if (slot === slots) {
        buffers.push({
          arrayStride: data[i + 1], stepMode: data[i + 2] ? "instance" : "vertex", attributes: [],
        });
        slots++;
      }
      buffers[slot].attributes.push({
        shaderLocation: data[i + 3], offset: data[i + 4], format,
      });
    }
    const gpu = get(device);
    const module = get(shader);
    const bindGroupLayouts = [get(layout0)];
    if (layout1) bindGroupLayouts.push(get(layout1));
    return hold(gpu.createRenderPipeline({
      label: text(fs, fsLen),
      layout: gpu.createPipelineLayout({ bindGroupLayouts }),
      vertex: { module, entryPoint: text(vs, vsLen), buffers },
      fragment: {
        module, entryPoint: text(fs, fsLen),
        targets, constants,
      },
      multisample: { count },
      depthStencil: z ? {
        format: "depth32float", depthWriteEnabled: z >= 2, depthCompare: "less-equal",
        depthBias: z === 3 ? 1 : 0, depthBiasSlopeScale: z === 3 ? 1.2 : 0,
      } : undefined,
    }));
  }

  function parseOverrides(overrides, length) {
    const constants = Object.create(null);
    if (length) {
      const lines = text(overrides, length).replace(/\n$/, "").split("\n");
      if (lines.length > 32) return null;
      for (const line of lines) {
        const [name, number, extra] = line.split("=");
        if (!name || !number || extra !== undefined || number.length > 63 ||
            !decimalNumber.test(number) || !Number.isFinite(Number(number))) return null;
        constants[name] = Number(number);
      }
    }
    return constants;
  }

  const env = {
    sgl_limit(device, which) {
      if (which === 3) return 0n;
      if (which === 4) return BigInt(get(device).limits.maxStorageTexturesPerShaderStage);
      if (which === 5) return BigInt(get(device).features.has("float32-filterable"));
      return BigInt(get(device).limits[limits[which]]);
    },
    sgl_buffer(device, size, usage) {
      return hold(get(device).createBuffer({ size: Number(size), usage }));
    },
    sgl_write(queue, buffer, ptr, length) {
      // Read the current ArrayBuffer each time because memory.grow detaches it.
      get(queue).writeBuffer(get(buffer), 0, memory().buffer, ptr >>> 0, length >>> 0);
    },
    sgl_rows(queue, buffer, ptr, rows) {
      env.sgl_write(queue, buffer, ptr, rows * 16);
    },
    sgl_texture(device, width, height, layers, format, sampleCount, usage) {
      return env.sgl_texture_ex(device, width, height, layers, 1, format, sampleCount, usage);
    },
    sgl_texture_ex(device, width, height, layers, mipLevelCount, format, sampleCount, usage) {
      const mips = mipLevelCount >>> 0;
      if (!mips || !formats[format]) return 0n;
      return hold(get(device).createTexture({
        mipLevelCount: mips, viewFormats: format <= 4 ? [formats[((format - 1) ^ 1) + 1]] : [],
        size: [width >>> 0, height >>> 0, layers >>> 0], format: formats[format],
        sampleCount: sampleCount >>> 0, usage: usage >>> 0,
      }));
    },
    sgl_view(texture, baseArrayLayer, arrayLayerCount) {
      const layers = arrayLayerCount >>> 0;
      return hold(get(texture).createView({
        baseArrayLayer: baseArrayLayer >>> 0, arrayLayerCount: layers || 1,
        dimension: layers === 1 ? "2d" : "2d-array",
      }));
    },
    sgl_view_mip(texture, baseArrayLayer, layers, baseMipLevel, mipLevelCount, format) {
      const mips = mipLevelCount >>> 0;
      const count = layers >>> 0;
      if (!mips || (format && !formats[format])) return 0n;
      return hold(get(texture).createView({
        baseArrayLayer: baseArrayLayer >>> 0, arrayLayerCount: count || 1,
        dimension: count === 1 ? "2d" : "2d-array",
        baseMipLevel: baseMipLevel >>> 0, mipLevelCount: mips, format: formats[format] || undefined,
      }));
    },
    sgl_sampler(device, compare, repeat, maxAnisotropy) {
      return env.sgl_sampler_filter(device, 1, compare, repeat, maxAnisotropy);
    },
    sgl_write_texture(queue, texture, x, y, layer, w, h, pitch, ptr, length) {
      if (!w || !h) return;
      const dst = get(texture);
      const row = (w >>> 0) * (texelBytes[formats.indexOf(dst.format)] ?? 4);
      if ((pitch >>> 0) < row || (length >>> 0) < ((h >>> 0) - 1) * (pitch >>> 0) + row) return;
      get(queue).writeTexture({ texture: dst, origin: [x, y, layer] },
        new Uint8Array(memory().buffer, ptr >>> 0, length >>> 0), { bytesPerRow: pitch >>> 0 }, [w, h, 1]);
    },
    sgl_sampler_filter(device, linear, compare, repeat, maxAnisotropy) {
      const filter = linear ? "linear" : "nearest";
      const address = repeat ? "repeat" : "clamp-to-edge";
      return hold(get(device).createSampler({
        minFilter: filter, magFilter: filter, mipmapFilter: linear && repeat ? "linear" : "nearest",
        addressModeU: address, addressModeV: address, maxAnisotropy: linear ? maxAnisotropy : 1,
        compare: compare ? "less-equal" : undefined,
      }));
    },
    sgl_shader(device, ptr, length) {
      return hold(get(device).createShaderModule({ code: text(ptr, length) }));
    },
    sgl_layout(device, ptr, count) {
      const data = words(ptr, count);
      const entries = [];
      for (let i = 0; i < count; i += 3) {
        entries.push({ binding: data[i], visibility: data[i + 1], ...bindings[data[i + 2]] });
      }
      return hold(get(device).createBindGroupLayout({ entries }));
    },
    sgl_layout_ex(device, ptr, count) {
      const n = count >>> 0;
      if (n % 4 || n > 128) return 0n;
      const data = words(ptr, n);
      const entries = [];
      for (let i = 0; i < n; i += 4) {
        const [binding, visibility, kind, format] = data.subarray(i, i + 4);
        if (!visibility || visibility > 7 || entries.some(e => e.binding === binding)) return 0n;
        if (kind >= 13 && kind <= 15) {
          if (!formats[format] || [2, 4, 6].includes(format)) return 0n;
          entries.push({ binding, visibility, storageTexture: { access: ["write-only", "read-only", "read-write"][kind - 13], format: formats[format] } });
        } else {
          if (!bindings[kind] || format) return 0n;
          entries.push({ binding, visibility, ...bindings[kind] });
        }
      }
      return hold(get(device).createBindGroupLayout({ entries }));
    },
    sgl_group(device, layout, ptr, count) {
      const data = new BigUint64Array(memory().buffer, ptr >>> 0, count);
      const entries = [];
      for (let i = 0; i < count; i += 3) {
        const obj = get(data[i + 2]);
        entries.push({ binding: Number(data[i]), resource: data[i + 1] === 1n ? { buffer: obj } : obj });
      }
      return hold(get(device).createBindGroup({ layout: get(layout), entries }));
    },
    sgl_pipeline(device, shader, layout0, layout1, vs, vsLen, fs, fsLen, format,
                 count, z, blend, override, nameLen, ptr, wordCount) {
      if (!formats[format] || blend > 3) return 0n;
      return pipeline(device, shader, layout0, layout1, vs, vsLen, fs, fsLen,
        [{ format: formats[format], blend: blends[blend] }], count, z,
        nameLen ? { [text(override, nameLen)]: 1 } : undefined, ptr, wordCount);
    },
    sgl_pipeline_ex(device, shader, layout0, layout1, vs, vsLen, fs, fsLen, targetPtr,
                    n, count, z, overrides, length, ptr, wordCount) {
      if (n < 3 || n > 12 || n % 3) return 0n;
      const data = words(targetPtr, n);
      const targets = [];
      for (let i = 0; i < n; i += 3) {
        if (!formats[data[i]] || data[i + 1] > 3 || data[i + 2] > 15) return 0n;
        targets.push({ format: formats[data[i]], blend: blends[data[i + 1]], writeMask: data[i + 2] || 15 });
      }
      const constants = parseOverrides(overrides, length);
      if (!constants) return 0n;
      return pipeline(device, shader, layout0, layout1, vs, vsLen, fs, fsLen, targets,
        count, z, constants, ptr, wordCount);
    },
    sgl_begin_mrt(encoder, views, n, ops, opCount, clears, clearCount, z, load, store) {
      if (n < 1 || n > 4 || opCount !== n * 2 || clearCount !== n * 4) return 0n;
      const ids = new BigUint64Array(memory().buffer, views >>> 0, n);
      const flags = words(ops, opCount);
      const rgba = new Float32Array(memory().buffer, clears >>> 0, clearCount);
      const colorAttachments = Array.from(ids, (id, i) => ({
        view: get(id), loadOp: flags[2 * i] ? "load" : "clear",
        storeOp: flags[2 * i + 1] ? "store" : "discard", clearValue: rgba.subarray(i * 4, i * 4 + 4),
      }));
      return hold(get(encoder).beginRenderPass({
        colorAttachments,
        depthStencilAttachment: z ? {
          view: get(z), depthClearValue: 1, depthLoadOp: load ? "load" : "clear",
          depthStoreOp: store ? "store" : "discard",
        } : undefined,
      }));
    },
    sgl_set_viewport(pass, x, y, w, h, min, max) { get(pass).setViewport(x, y, w, h, min, max); },
    sgl_set_scissor(pass, x, y, w, h) { get(pass).setScissorRect(x, y, w, h); },
    sgl_draw_vertices(pass, first, count) {
      get(pass).draw(count >>> 0, 1, first >>> 0);
    },
    sgl_begin(encoder, target, z, resolve, load, store, query, start, end) {
      color.view = get(target);
      color.resolveTarget = resolve ? get(resolve) : undefined;
      color.loadOp = load ? "load" : "clear";
      color.storeOp = store ? "store" : "discard";
      if (z) {
        depth.view = get(z);
        depth.depthLoadOp = color.loadOp;
        depth.depthStoreOp = color.storeOp;
      }
      passDesc.depthStencilAttachment = z ? depth : undefined;
      if (query) {
        stamps.querySet = get(query);
        // Wasm i32 carries the missing index UINT32_MAX as -1.
        stamps.beginningOfPassWriteIndex = start === -1 ? undefined : start >>> 0;
        stamps.endOfPassWriteIndex = end === -1 ? undefined : end >>> 0;
      }
      passDesc.timestampWrites = query ? stamps : undefined;
      try {
        return hold(get(encoder).beginRenderPass(passDesc));
      } finally {
        color.view = color.resolveTarget = depth.view = stamps.querySet = undefined;
      }
    },
    sgl_set_pipeline(pass, pipeline) { get(pass).setPipeline(get(pipeline)); },
    sgl_set_group(pass, slot, group) { get(pass).setBindGroup(slot, get(group)); },
    sgl_vertex(pass, slot, buffer) { get(pass).setVertexBuffer(slot, get(buffer)); },
    sgl_index(pass, buffer) { get(pass).setIndexBuffer(get(buffer), "uint32"); },
    sgl_draw(pass, indexed, count, instances, first) {
      if (indexed) get(pass).drawIndexed(count >>> 0, instances >>> 0, 0, 0, first >>> 0);
      else get(pass).draw(count >>> 0, instances >>> 0, 0, first >>> 0);
    },
    sgl_end(pass) {
      get(pass).end();
      release(pass);
    },
    sgl_compute_pipeline(device, shader, layout0, layout1, entry, len, overrides, length) {
      const constants = parseOverrides(overrides, length);
      if (!len || !constants) return 0n;
      const gpu = get(device);
      const bindGroupLayouts = [get(layout0)];
      if (layout1) bindGroupLayouts.push(get(layout1));
      const entryPoint = text(entry, len);
      return hold(gpu.createComputePipeline({
        label: entryPoint, layout: gpu.createPipelineLayout({ bindGroupLayouts }),
        compute: { module: get(shader), entryPoint, constants },
      }));
    },
    sgl_begin_compute(encoder, query, start, end) {
      return hold(get(encoder).beginComputePass({
        timestampWrites: query ? {
          querySet: get(query),
          beginningOfPassWriteIndex: start === -1 ? undefined : start >>> 0,
          endOfPassWriteIndex: end === -1 ? undefined : end >>> 0,
        } : undefined,
      }));
    },
    sgl_set_compute_pipeline(pass, pipeline) { get(pass).setPipeline(get(pipeline)); },
    sgl_set_compute_group(pass, slot, group) { get(pass).setBindGroup(slot >>> 0, get(group)); },
    sgl_dispatch(pass, x, y, z) { get(pass).dispatchWorkgroups(x >>> 0, y >>> 0, z >>> 0); },
    sgl_dispatch_indirect(pass, buffer, offset) { get(pass).dispatchWorkgroupsIndirect(get(buffer), Number(offset)); },
    sgl_end_compute(pass) { env.sgl_end(pass); },
    sgl_copy_texture(encoder, src, sm, sl, dst, dm, dl, w, h, layers) {
      const ew = w >>> 0, eh = h >>> 0, el = layers >>> 0;
      if (!ew || !eh || !el) return;
      get(encoder).copyTextureToTexture({ texture: get(src), mipLevel: sm >>> 0, origin: [0, 0, sl >>> 0] },
        { texture: get(dst), mipLevel: dm >>> 0, origin: [0, 0, dl >>> 0] }, [ew, eh, el]);
    },
    sgl_clear_buffer(encoder, buffer, offset, size) {
      const len = BigInt.asUintN(64, size);
      offset = BigInt.asUintN(64, offset);
      if (len === 0n) return;
      if (len === 0xffffffffffffffffn) get(encoder).clearBuffer(get(buffer), Number(offset));
      else get(encoder).clearBuffer(get(buffer), Number(offset), Number(len));
    },
    sgl_release(_kind, handle) { release(handle); },
    sgl_retain(_kind, handle) { if (handle) slots[Number(handle)].refs++; },
    sgl_retain_view(view) { slots[Number(view)].refs++; },
  };
  return { env, hold, release };
}
