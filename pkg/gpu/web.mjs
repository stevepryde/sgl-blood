// SPDX-License-Identifier: MIT OR Apache-2.0
// Browser side of driver.h. Create one bridge per Wasm instance. Supply a getter
// for its exported memory, and instantiate the module with { env: bridge.env }.
// The host uses hold(object) to lend a WebGPU object to Blood and release(id)
// when the loan ends. The host owns submission, error scopes and presentation.
const formats = [null, "rgba8unorm", "rgba8unorm-srgb", "bgra8unorm", "bgra8unorm-srgb",
  "rgba16float", "depth32float"];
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
];
const add = { srcFactor: "one", dstFactor: "one" };
const blends = [
  undefined,
  {
    color: { srcFactor: "src-alpha", dstFactor: "one-minus-src-alpha" },
    alpha: { srcFactor: "zero", dstFactor: "one" },
  },
  { color: add, alpha: add },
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

  const env = {
    sgl_limit(device, which) {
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
      return hold(get(device).createTexture({
        size: [width, height, layers], format: formats[format], sampleCount, usage,
      }));
    },
    sgl_view(texture, baseArrayLayer, arrayLayerCount) {
      return hold(get(texture).createView({
        baseArrayLayer, arrayLayerCount, dimension: arrayLayerCount === 1 ? "2d" : "2d-array",
      }));
    },
    sgl_sampler(device, compare, repeat, maxAnisotropy) {
      const address = repeat ? "repeat" : "clamp-to-edge";
      return hold(get(device).createSampler({
        minFilter: "linear", magFilter: "linear", mipmapFilter: repeat ? "linear" : "nearest",
        addressModeU: address, addressModeV: address, maxAnisotropy,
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
      const gpu = get(device);
      const module = get(shader);
      const bindGroupLayouts = [get(layout0)];
      if (layout1) bindGroupLayouts.push(get(layout1));
      const buffers = [];
      const data = wordCount ? words(ptr, wordCount) : [];
      for (let i = 0; i < wordCount; i += 6) {
        const slot = data[i];
        buffers[slot] ??= {
          arrayStride: data[i + 1], stepMode: data[i + 2] ? "instance" : "vertex", attributes: [],
        };
        buffers[slot].attributes.push({
          shaderLocation: data[i + 3], offset: data[i + 4], format: attributes[data[i + 5]],
        });
      }
      return hold(gpu.createRenderPipeline({
        label: text(fs, fsLen),
        layout: gpu.createPipelineLayout({ bindGroupLayouts }),
        vertex: { module, entryPoint: text(vs, vsLen), buffers },
        fragment: {
          module, entryPoint: text(fs, fsLen),
          targets: [{ format: formats[format], blend: blends[blend] }],
          constants: nameLen ? { [text(override, nameLen)]: 1 } : undefined,
        },
        multisample: { count },
        depthStencil: z ? {
          format: "depth32float", depthWriteEnabled: z >= 2, depthCompare: "less-equal",
          depthBias: z === 3 ? 1 : 0, depthBiasSlopeScale: z === 3 ? 1.2 : 0,
        } : undefined,
      }));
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
    sgl_release(_kind, handle) { release(handle); },
    sgl_retain_view(view) { slots[Number(view)].refs++; },
  };
  return { env, hold, release };
}
