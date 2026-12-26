// SPDX-License-Identifier: MIT OR Apache-2.0
// Browser side of driver.h. Create one bridge per Wasm instance. Supply a getter
// for its exported memory, and instantiate the module with { env: bridge.env }.
// The host uses hold(object) to lend a WebGPU object to Blood and release(id)
// when the loan ends. The host owns submission, error scopes and presentation.
const formats = [null, "rgba8unorm", "rgba8unorm-srgb", "bgra8unorm", "bgra8unorm-srgb",
  "rgba16float", "depth32float", "r8unorm", "rg8uint", "r16float", "r32float",
  "rg16float", "rg32float", "rgba32float", "r32uint", "rg8unorm", "r16uint", "r8uint",
  "rg11b10ufloat", "rgb10a2unorm", "rg32uint", "rgba32uint", "stencil8", "depth32float-stencil8",
  "bc7-rgba-unorm", "bc7-rgba-unorm-srgb", "bc6h-rgb-ufloat", "etc2-rgba8unorm", "astc-4x4-unorm"];
const texelBytes = [0, 4, 4, 4, 4, 8, 4, 1, 2, 2, 4, 4, 8, 16, 4, 2, 2, 1, 4, 4, 8, 16, 1, 8, 16, 16, 16, 16, 16];
const limits = ["maxTextureDimension2D", "maxBufferSize", "maxStorageBufferBindingSize",
  null, "maxStorageTexturesPerShaderStage", null, "maxSampledTexturesPerShaderStage", "maxBindGroups",
  "maxComputeWorkgroupsPerDimension", null, null, null, null, "maxTextureDimension3D", "maxTextureArrayLayers",
  "maxColorAttachmentBytesPerSample"];
const features = {3:"rg11b10ufloat-renderable", 5:"float32-filterable", 9:"shader-f16", 10:"texture-compression-bc",
  11:"texture-compression-etc2", 12:"texture-compression-astc", 16:"depth-clip-control", 24:"subgroups"};
const u64 = n => Number(BigInt.asUintN(64, n));
const compare = [undefined,"less-equal","greater-equal","greater","less","always","equal"];
const modes = ["clamp-to-edge","repeat","mirror-repeat"];
const dims = [null,"2d","2d-array","cube","cube-array","3d"];
const attributes = [null, "float32x2", "float32x3", "float32x4", "unorm16x4", "float32", "uint32"];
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
for (const [kind, sampleType, viewDimension] of [
  [16,"float","cube"], [17,"float","cube-array"], [18,"float","3d"],
  [19,"unfilterable-float","2d-array"], [20,"uint","2d-array"], [21,"uint","3d"],
  [22,"unfilterable-float","2d"], [23,"depth","2d"],
]) bindings[kind] = {texture: {sampleType, viewDimension, multisampled: kind >= 22}};
bindings[29] = {texture: {sampleType:"unfilterable-float", viewDimension:"3d"}};
bindings[28] = {buffer: {type:"uniform", hasDynamicOffset:true}};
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
  { color: {srcFactor:"src-alpha",dstFactor:"one-minus-src-alpha"}, alpha:over },
  { color: {srcFactor:"src-alpha",dstFactor:"one"}, alpha:over },
  { color: over, alpha:{} },
  { color: {srcFactor:"one-minus-dst",dstFactor:"one"}, alpha:{} },
  { color: add, alpha:{} },
  { color: {srcFactor:"constant",dstFactor:"one-minus-constant"}, alpha:{srcFactor:"zero",dstFactor:"one"} },
  { color: {srcFactor:"zero",dstFactor:"src-alpha"}, alpha:{srcFactor:"zero",dstFactor:"src-alpha"} },
  { color: {srcFactor:"constant",dstFactor:"zero"}, alpha:{srcFactor:"constant",dstFactor:"zero"} },
];

export function webGPU(memory, validator) {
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
    const slot = slots[u64(id)];
    if (--slot.refs === 0) {
      // A group or recorded command may still own this resource. Explicit
      // destroy() here would invalidate other live WebGPU objects.
      slot.value = null;
      free.push(slot);
    }
  }
  const get = id => slots[u64(id)].value;
  const decoder = new TextDecoder();
  const text = (ptr, length) => decoder.decode(new Uint8Array(memory().buffer, ptr >>> 0, length));
  const words = (ptr, count) => count ? new Uint32Array(memory().buffer, ptr >>> 0, count >>> 0) : [];
  const ids = (ptr, n) => n ? new BigUint64Array(memory().buffer, ptr >>> 0, n >>> 0) : [];
  function layouts(ptr, n) {
    if ((n >>> 0) > 4) return null;
    const list = ids(ptr,n);
    return list.includes(0n) ? null : Array.from(list,get);
  }
  function sampler(device, mag, min, mip, cmp, u, v, w, aniso) {
    if ((mag >>> 0) > 1 || (min >>> 0) > 1 || (mip >>> 0) > 2 || (cmp >>> 0) > 6 ||
        !modes[u] || !modes[v] || !modes[w] || aniso < 1 || aniso > 16 ||
        (aniso > 1 && (!mag || !min || mip !== 2))) return 0n;
    return hold(get(device).createSampler({
      magFilter: mag ? "linear" : "nearest", minFilter: min ? "linear" : "nearest",
      mipmapFilter: mip === 2 ? "linear" : "nearest", lodMaxClamp: mip ? 32 : 0.25,
      compare: compare[cmp], addressModeU: modes[u], addressModeV: modes[v], addressModeW: modes[w],
      maxAnisotropy: aniso,
    }));
  }

  // beginRenderPass consumes its descriptor synchronously. Reuse it across
  // passes without holding on to old attachments after a resize.
  const color = { clearValue: { r: 0, g: 0, b: 0, a: 0 } };
  const depth = { depthClearValue: 1 };
  const stamps = {};
  const passDesc = { colorAttachments: [color] };

  const decimalNumber = /^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/;

  function pipeline(device, shader, layout0, layout1, vs, vsLen, fs, fsLen,
                    targets, count, z, constants, ptr, wordCount, groups, state) {
    if (wordCount % 6 || wordCount / 6 > 16) return 0n;
    const buffers = [];
    let slots = 0;
    const data = wordCount ? words(ptr, wordCount) : [];
    for (let i = 0; i < wordCount; i += 6) {
      const slot = data[i];
      const format = attributes[data[i + 5]];
      if (slot >= 8 || slot > slots || (slots > 0 && slot < slots - 1) || !format) return 0n;
      if (state) {
        const stride = data[i+1], step = data[i+2], offset = data[i+4];
        if (stride % 4 || step > 1 || offset % 4 || offset + [0,8,12,16,8,4,4][data[i+5]] > stride ||
            (i && data[i-6] === slot && (stride !== data[i-5] || step !== data[i-4]))) return 0n;
        for (let j = 0; j < i; j += 6) if (data[j+3] === data[i+3]) return 0n;
      }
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
    const bindGroupLayouts = groups ?? [get(layout0)];
    let primitive, depthStencil;
    if (state) {
      const [, strip, cull, cw, format, write, cmp, bias, , stencil] = state;
      primitive = { topology: strip ? "triangle-strip" : "triangle-list",
        cullMode: ["none","front","back"][cull], frontFace: (cw & 1) ? "cw" : "ccw", unclippedDepth: !!(cw & 2) };
      const face = stencil ? {compare: ["","always","equal","not-equal"][stencil],
        passOp: stencil === 1 ? "replace" : "keep"} : undefined;
      if (format) depthStencil = {
        format: formats[format], depthWriteEnabled: !!write, depthCompare: compare[cmp],
        depthBias: bias | 0, depthBiasSlopeScale: new Float32Array(state.buffer,state.byteOffset+32,1)[0],
        stencilFront: face, stencilBack: face, stencilWriteMask: stencil === 1 ? 255 : 0,
      };
    }
    if (layout1) bindGroupLayouts.push(get(layout1));
    return hold(gpu.createRenderPipeline({
      label: text(fs, fsLen),
      layout: gpu.createPipelineLayout({ bindGroupLayouts }),
      primitive,
      vertex: { module, entryPoint: text(vs, vsLen), buffers, constants: state ? constants : undefined },
      fragment: state && !fsLen ? undefined : {
        module, entryPoint: text(fs, fsLen),
        targets, constants,
      },
      multisample: { count },
      depthStencil: state ? depthStencil : z ? {
        format: "depth32float", depthWriteEnabled: z >= 2, depthCompare: "less-equal",
        depthBias: z === 3 ? 1 : 0, depthBiasSlopeScale: z === 3 ? 1.2 : 0,
      } : undefined,
    }));
  }

  function parseOverrides(overrides, length, strict = false) {
    if (strict && (length >>> 0) > 8192) return null;
    if (strict && length && new Uint8Array(memory().buffer,overrides>>>0,length).some(b=>b>127)) return null;
    const constants = Object.create(null);
    if (length) {
      const lines = text(overrides, length).replace(/\n$/, "").split("\n");
      if (lines.length > 32) return null;
      for (const line of lines) {
        const [name, number, extra] = line.split("=");
        if (!name || !number || extra !== undefined || number.length > 63 ||
            !decimalNumber.test(number) || !Number.isFinite(Number(number))) return null;
        if (strict && (!/^[a-zA-Z_][a-zA-Z_0-9]{0,127}$/.test(name) || name in constants)) return null;
        constants[name] = Number(number);
      }
    }
    return constants;
  }

  const env = {
    sgl_limit(device, which) {
      if (features[which]) return BigInt(get(device).features.has(features[which]));
      return limits[which] ? BigInt(get(device).limits[limits[which]]) : 0n;
    },
    sgl_buffer(device, size, usage) {
      return hold(get(device).createBuffer({ size: u64(size), usage: usage >>> 0 }));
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
        mipLevelCount: mips, viewFormats: format === 24 || format === 25 ? [formats[format ^ 1]] : format <= 4 ? [formats[((format - 1) ^ 1) + 1]] : [],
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
      env.sgl_write_texture_3d(queue,texture,x,y,layer,0,w,h,1,pitch,0,ptr,length);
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
      if (n % 4 || n > 256) return 0n;
      const data = words(ptr, n);
      const entries = [];
      for (let i = 0; i < n; i += 4) {
        const [binding, visibility, kind, format] = data.subarray(i, i + 4);
        if (!visibility || visibility > 7 || entries.some(e => e.binding === binding)) return 0n;
        if ((kind >= 13 && kind <= 15) || (kind >= 24 && kind <= 27)) {
          if (!formats[format] || format > 21 || [2, 4, 6].includes(format)) return 0n;
          entries.push({ binding, visibility, storageTexture: { access: ["write-only", "read-only", "read-write"][kind >= 24 ? Math.max(0,kind-25) : kind-13], viewDimension: kind === 24 ? "2d-array" : kind > 24 ? "3d" : "2d", format: formats[format] } });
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
    sgl_set_group_dynamic(pass, slot, group, ptr, count) {
      if ((count >>> 0) > 64 || (!ptr && count)) return;
      get(pass).setBindGroup(slot >>> 0, get(group), words(ptr, count));
    },
    sgl_vertex(pass, slot, buffer) { get(pass).setVertexBuffer(slot, get(buffer)); },
    sgl_index(pass, buffer) { get(pass).setIndexBuffer(get(buffer), "uint32"); },
    sgl_draw(pass, indexed, count, instances, first) {
      if (indexed) get(pass).drawIndexed(count >>> 0, instances >>> 0, 0, 0, first >>> 0);
      else get(pass).draw(count >>> 0, instances >>> 0, 0, first >>> 0);
    },
    sgl_draw_indexed(pass, count, instances, first_index, base_vertex, first_instance) {
      get(pass).drawIndexed(count >>> 0, instances >>> 0, first_index >>> 0, base_vertex | 0, first_instance >>> 0);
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
    sgl_set_compute_group_dynamic(pass, slot, group, ptr, count) {
      if ((count >>> 0) > 64 || (!ptr && count)) return;
      get(pass).setBindGroup(slot >>> 0, get(group), words(ptr, count));
    },
    sgl_dispatch(pass, x, y, z) { get(pass).dispatchWorkgroups(x >>> 0, y >>> 0, z >>> 0); },
    sgl_dispatch_indirect(pass, buffer, offset) { get(pass).dispatchWorkgroupsIndirect(get(buffer), u64(offset)); },
    sgl_end_compute(pass) { env.sgl_end(pass); },
    sgl_copy_texture(encoder, src, sm, sl, dst, dm, dl, w, h, layers) {
      const ew = w >>> 0, eh = h >>> 0, el = layers >>> 0;
      if (!ew || !eh || !el) return;
      get(encoder).copyTextureToTexture({ texture: get(src), mipLevel: sm >>> 0, origin: [0, 0, sl >>> 0] },
        { texture: get(dst), mipLevel: dm >>> 0, origin: [0, 0, dl >>> 0] }, [ew, eh, el]);
    },
    sgl_clear_buffer(encoder, buffer, offset, size) {
      const len = BigInt.asUintN(64, size);
      if (len === 0n) return;
      if (len === 0xffffffffffffffffn) get(encoder).clearBuffer(get(buffer), u64(offset));
      else get(encoder).clearBuffer(get(buffer), u64(offset), Number(len));
    },
    sgl_texture_3d(device,w,h,d,mips,format,usage) {
      if (!w || !h || !d || !mips || !formats[format]) return 0n;
      return hold(get(device).createTexture({dimension:"3d", size:[w>>>0,h>>>0,d>>>0],
        mipLevelCount:mips>>>0, format:formats[format], usage:usage>>>0}));
    },
    sgl_view_ex(texture,dim,base,layers,mip,mips,format,aspect) {
      if (!dims[dim] || !layers || !mips || (format && !formats[format]) || (aspect>>>0)>2 ||
          (dim===1 && layers!==1) || (dim===3 && layers!==6) || (dim===4 && (layers>>>0)%6) ||
          (dim===5 && (base || layers!==1))) return 0n;
      return hold(get(texture).createView({dimension:dims[dim],baseArrayLayer:base>>>0,arrayLayerCount:layers>>>0,
        baseMipLevel:mip>>>0,mipLevelCount:mips>>>0,format:formats[format]||undefined,
        aspect:["all","depth-only","stencil-only"][aspect]}));
    },
    sgl_sampler_ex(device,linear,mip,cmp,u,v,w,aniso) {
      if ((mip>>>0)>1) return 0n;
      return sampler(device,linear,linear,1+mip,cmp,u,v,w,aniso);
    },
    sgl_sampler_material(device,mag,min,mip,u,v,aniso) { return sampler(device,mag,min,mip,0,u,v,0,aniso); },
    sgl_write_texture_3d(queue,texture,x,y,z,mip,w,h,d,pitch,rows,ptr,length) {
      if (!w || !h || !d) return;
      const dst = get(texture), code = formats.indexOf(dst.format);
      const block = code >= 24 ? 4 : 1;
      const row = Math.ceil((w>>>0)/block) * (texelBytes[code] ?? 4), height = Math.ceil((h>>>0)/block);
      pitch >>>= 0; rows >>>= 0; d >>>= 0;
      if (pitch < row || (d>1 && rows<height) || (length>>>0)<((d-1)*rows+height-1)*pitch+row) return;
      get(queue).writeTexture({texture:dst,origin:[x>>>0,y>>>0,z>>>0],mipLevel:mip>>>0},
        new Uint8Array(memory().buffer,ptr>>>0,length>>>0),{bytesPerRow:pitch,rowsPerImage:rows||undefined},[w>>>0,h>>>0,d]);
    },
    sgl_write_offset(queue,buffer,offset,ptr,length) {
      if (length) get(queue).writeBuffer(get(buffer),u64(offset),memory().buffer,ptr>>>0,length>>>0);
    },
    sgl_copy_buffer(encoder,src,so,dst,to,size) {
      if (size) get(encoder).copyBufferToBuffer(get(src),u64(so),get(dst),u64(to),u64(size));
    },
    sgl_copy_texture_to_buffer(encoder,src,mip,layer,x,y,w,h,dst,offset,pitch,rows) {
      if (w && h) get(encoder).copyTextureToBuffer({texture:get(src),mipLevel:mip>>>0,origin:[x>>>0,y>>>0,layer>>>0]},
        {buffer:get(dst),offset:u64(offset),bytesPerRow:pitch>>>0,rowsPerImage:(rows>>>0)||undefined},[w>>>0,h>>>0,1]);
    },
    sgl_draw_indexed_indirect(pass,buffer,offset) { get(pass).drawIndexedIndirect(get(buffer),u64(offset)); },
    sgl_draw_indirect(pass,buffer,offset) { get(pass).drawIndirect(get(buffer),u64(offset)); },
    sgl_index_ex(pass,buffer,offset,size,wide) {
      get(pass).setIndexBuffer(get(buffer),wide?"uint32":"uint16",u64(offset),size?u64(size):undefined);
    },
    sgl_vertex_ex(pass,slot,buffer,offset,size) {
      get(pass).setVertexBuffer(slot>>>0,get(buffer),u64(offset),size?u64(size):undefined);
    },
    sgl_set_stencil_ref(pass,value) { get(pass).setStencilReference(value>>>0); },
    sgl_set_blend_constant(pass,r,g,b,a) { get(pass).setBlendConstant({r,g,b,a}); },
    sgl_group_ex(device,layout,ptr,n) {
      if (n%5 || (n>>>0)>320) return 0n;
      const data = ids(ptr,n), entries = [];
      for (let i=0;i<n;i+=5) {
        const [binding,kind,id,offset,size] = data.subarray(i,i+5);
        if (binding>0xffffffffn || kind<1n || kind>3n || !id || (kind!==1n && (offset || size)) ||
            offset+size>0xffffffffffffffffn || entries.some(e=>e.binding===Number(binding))) return 0n;
        entries.push({binding:Number(binding),resource:kind===1n ?
          {buffer:get(id),offset:Number(offset),size:size?Number(size):undefined} : get(id)});
      }
      return hold(get(device).createBindGroup({layout:get(layout),entries}));
    },
    sgl_compute_pipeline_ex(device,shader,lp,n,entry,len,op,ol) {
      const bindGroupLayouts = layouts(lp,n), constants = parseOverrides(op,ol,true);
      if (!bindGroupLayouts || !constants || !len || (len>>>0)>256) return 0n;
      const gpu = get(device), entryPoint = text(entry,len);
      return hold(gpu.createComputePipeline({label:entryPoint,layout:gpu.createPipelineLayout({bindGroupLayouts}),
        compute:{module:get(shader),entryPoint,constants}}));
    },
    sgl_pipeline_3d(device,shader,lp,n,vs,nv,fs,nf,tp,nt,sp,ns,op,ol,ap,na) {
      if (!nv || (nv>>>0)>256 || (nf>>>0)>256 || (nt>>>0)>24 || nt%3 || (nt && !nf) ||
          ns!==10 || (na>>>0)>96) return 0n;
      const groups = layouts(lp,n), constants = parseOverrides(op,ol,true);
      if (!groups || !constants) return 0n;
      const s = words(sp,ns), t = words(tp,nt), targets = [];
      if (![1,4].includes(s[0]) || s[1]>1 || s[2]>2 || s[3]>3 || ![0,6,22,23].includes(s[4]) ||
          s[5]>1 || s[6]>6 || (s[8]&0x7f800000)===0x7f800000 || s[9]>3 || (s[9] && s[4]<22) ||
          (!nt && !s[4]) || ((!s[4] || s[4]===22) && (s[5] || s[6] || s[7] || s[8]))) return 0n;
      for (let i=0;i<nt;i+=3) {
        if (!t[i] && !t[i+1] && !t[i+2]) { targets.push(null); continue; }
        if (!t[i] || t[i]===6 || t[i]>21 || t[i+1]>11 || t[i+2]>15) return 0n;
        targets.push({format:formats[t[i]],blend:blends[t[i+1]],writeMask:t[i+2]});
      }
      return pipeline(device,shader,0n,0n,vs,nv,fs,nf,targets,s[0],0,constants,ap,na,groups,s);
    },
    sgl_begin_render_3d(encoder,vp,n,rp,nr,op,no,cp,nc,depth,zp,nz,clear,stencil,query,start,end) {
      if ((n>>>0)>8 || (nr && nr!==n) || no!==n*2 || nc!==n*4 ||
          (depth ? nz!==3 && nz!==6 : nz!==0)) return 0n;
      const views = ids(vp,n), resolves = ids(rp,nr), ops = words(op,no), z = words(zp,nz);
      if ((!depth && !views.some(Boolean)) || ops.some(x=>x>1) || z.some(x=>x>1) ||
          (depth && !z[2] && !z[0] && !(clear>=0 && clear<=1))) return 0n;
      const load = x=>x?"load":"clear", store = x=>x?"store":"discard";
      const colorAttachments = Array.from(views,(v,i)=>!v?null:({
        view:get(v), resolveTarget:resolves[i]?get(resolves[i]):undefined,
        loadOp:load(ops[i*2]),storeOp:store(ops[i*2+1]),clearValue:new Float32Array(memory().buffer,(cp>>>0)+16*i,4)
      }));
      let depthStencilAttachment;
      if (depth) {
        const a = depthStencilAttachment = {view:get(depth),depthReadOnly:!!z[2],stencilReadOnly:nz===3 || !!z[5]};
        if (!a.depthReadOnly) Object.assign(a,{depthLoadOp:load(z[0]),depthStoreOp:store(z[1]),depthClearValue:clear});
        if (!a.stencilReadOnly) Object.assign(a,{stencilLoadOp:load(z[3]),stencilStoreOp:store(z[4]),stencilClearValue:stencil>>>0});
      }
      const index = x=>(x>>>0)===0xffffffff?undefined:x>>>0;
      return hold(get(encoder).beginRenderPass({colorAttachments,depthStencilAttachment,
        timestampWrites:query?{querySet:get(query),beginningOfPassWriteIndex:index(start),endOfPassWriteIndex:index(end)}:undefined}));
    },
    sgl_r3d_validate(kind,tier,...args) {
      if (!validator) return 0;
      const {memory:wasm,shader_alloc,shader_free,sgl_r3d_validate} = validator;
      const host = memory().buffer;
      let total = 0;
      for (let i=0;i<10;i+=2) {
        args[i] >>>= 0; args[i+1] >>>= 0;
        if (args[i]+args[i+1]>host.byteLength) return 0;
        total += args[i+1];
      }
      if (total>64*1024*1024) return 0;
      let base;
      try {
        base = shader_alloc(total)>>>0;
        let at = base;
        const slices = [];
        for (let i=0;i<10;i+=2) {
          const len = args[i+1];
          slices.push(at,len);
          if (i<8) new Uint8Array(wasm.buffer,at,len).set(new Uint8Array(host,args[i],len));
          at += len;
        }
        const used = sgl_r3d_validate(kind>>>0,tier>>>0,...slices)>>>0;
        if (used && used<=args[9]) new Uint8Array(host,args[8],used).set(new Uint8Array(wasm.buffer,slices[8],used));
        return used;
      } catch {
        return 0;
      } finally { if (base !== undefined) shader_free(base,total); }
    },
    sgl_layout_ray_maps() { return 0n; },
    sgl_group_ray_maps() { return 0n; },
    sgl_blas_create() { return 0n; },
    sgl_blas_prepare_compact() {},
    sgl_blas_compact_status() { return 3; },
    sgl_blas_compact() { return 0n; },
    sgl_tlas_create() { return 0n; },
    sgl_build_accel() {},
    sgl_multi_draw_indexed_indirect() {},
    sgl_multi_draw_indirect() {},
    sgl_metalfx_create() { return 0n; },
    sgl_metalfx_encode() { return 0; },
    sgl_release(_kind, handle) { release(handle); },
    sgl_retain(_kind, handle) { if (handle) slots[u64(handle)].refs++; },
    sgl_retain_view(view) { slots[u64(view)].refs++; },
  };
  return { env, hold, release };
}
