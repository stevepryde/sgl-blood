// SPDX-License-Identifier: MIT OR Apache-2.0
import assert from "node:assert/strict";
import test from "node:test";
import { setImmediate } from "node:timers/promises";
import { webGPU } from "./web.mjs";

function setup() {
  const memory = new WebAssembly.Memory({ initial: 1 });
  return { memory, ...webGPU(() => memory) };
}

function pipelines(device) {
  const bridge = setup();
  const { memory, hold, env } = bridge;
  const gpu = hold({ createPipelineLayout: () => ({}), ...device });
  const shader = hold({}), layout = hold({});
  new Uint8Array(memory.buffer, 8).set(new TextEncoder().encode("vsfscs"));
  new BigUint64Array(memory.buffer, 16)[0] = layout;
  new Uint32Array(memory.buffer, 24).set([1, 0, 15]); // RGBA8, replace, all channels
  new Uint32Array(memory.buffer, 40)[0] = 1; // single sample
  return {
    ...bridge,
    render: () => env.sgl_pipeline(gpu, shader, layout, 0n, 8, 2, 10, 2, 1, 1, 0, 0, 0, 0, 0, 0),
    mrt: () => env.sgl_pipeline_ex(gpu, shader, layout, 0n, 8, 2, 10, 2, 24, 3, 1, 0, 0, 0, 0, 0),
    render3d: () => env.sgl_pipeline_3d(gpu, shader, 16, 1, 8, 2, 10, 2, 24, 3, 40, 10, 0, 0, 0, 0),
    compute: () => env.sgl_compute_pipeline(gpu, shader, layout, 0n, 12, 2, 0, 0),
    computeEx: () => env.sgl_compute_pipeline_ex(gpu, shader, 16, 1, 12, 2, 0, 0),
  };
}

test("planning starts all variants, suppresses disposable draws, and binds completed pipelines in place", async () => {
  const renders = [], computes = [];
  function start(jobs) {
    const job = Promise.withResolvers();
    jobs.push(job);
    return job.promise;
  }
  const b = pipelines({
    createRenderPipelineAsync: () => start(renders),
    createComputePipelineAsync: () => start(computes),
  });
  const { env, hold } = b;
  const calls = [];
  const pass = hold({
    setPipeline: p => calls.push(p),
    draw: () => calls.push("draw"),
    dispatchWorkgroups: () => calls.push("dispatch"),
  });
  const indirect = hold({});
  let plain, mrt, scene, compute, extended, done = false;
  const plan = b.compilePipelines(() => {
    plain = b.render();
    mrt = b.mrt();
    scene = b.render3d();
    compute = b.compute();
    extended = b.computeEx();
    env.sgl_set_pipeline(pass, scene);
    env.sgl_draw(pass, 0, 3, 1, 0);
    env.sgl_draw_vertices(pass, 0, 3);
    env.sgl_draw_indexed(pass, 3, 1, 0, 0, 0);
    env.sgl_draw_indirect(pass, indirect, 0n);
    env.sgl_draw_indexed_indirect(pass, indirect, 0n);
    env.sgl_set_compute_pipeline(pass, extended);
    env.sgl_dispatch(pass, 1, 1, 1);
    env.sgl_dispatch_indirect(pass, indirect, 0n);
    return 77;
  }).then(result => { done = true; return result; });
  assert.deepEqual(calls, []);
  assert.throws(() => env.sgl_set_pipeline(pass, scene), /Await/);
  await assert.rejects(b.compilePipelines(() => b.render()), /in progress/);
  assert.equal(renders.length, 3);
  assert.equal(computes.length, 2);
  const objects = Array.from({ length: 5 }, () => ({}));
  computes[1].resolve(objects[4]);
  renders[2].resolve(objects[2]);
  renders[0].resolve(objects[0]);
  renders[1].resolve(objects[1]);
  await setImmediate();
  assert.equal(done, false);
  computes[0].resolve(objects[3]);
  assert.equal(await plan, 77);
  for (const id of [plain, mrt, scene]) env.sgl_set_pipeline(pass, id);
  for (const id of [compute, extended]) env.sgl_set_compute_pipeline(pass, id);
  env.sgl_draw(pass, 0, 3, 1, 0);
  env.sgl_dispatch(pass, 1, 1, 1);
  objects.forEach((pipeline, i) => assert.equal(calls[i], pipeline));
  assert.deepEqual(calls.slice(5), ["draw", "dispatch"]);
});

test("a rejected pipeline waits for its siblings, leaves normal calls live and permits a fresh plan", async () => {
  const render = Promise.withResolvers(), compute = Promise.withResolvers();
  const sync = {}, error = new Error("bad shader");
  const b = pipelines({
    createRenderPipelineAsync: () => render.promise,
    createComputePipelineAsync: () => compute.promise,
    createRenderPipeline: () => sync,
  });
  const bound = [], pass = b.hold({ setPipeline: p => bound.push(p) });
  let broken, done = false;
  const plan = b.compilePipelines(() => {
    broken = b.render();
    b.compute();
    b.release(b.mrt());
  });
  const replacement = b.render();
  const failure = assert.rejects(plan, error).then(() => { done = true; });
  render.reject(error);
  await setImmediate();
  assert.equal(done, false);
  b.env.sgl_set_pipeline(pass, replacement);
  assert.equal(bound[0], sync);
  const working = {};
  compute.resolve(working);
  await failure;
  assert.throws(() => b.env.sgl_set_pipeline(pass, broken), /failed/);
  b.release(broken);
  const fresh = await b.compilePipelines(b.computeEx);
  b.env.sgl_set_compute_pipeline(pass, fresh);
  assert.equal(bound[1], working);
});

test("releasing an in-flight handle protects its replacement, retaining keeps its result", async () => {
  const b = pipelines({
    createRenderPipelineAsync: async () => ({}),
    createComputePipelineAsync: async () => retained,
  });
  const retained = {}, replacement = {};
  const bound = [], pass = b.hold({ setPipeline: p => bound.push(p) });
  let first, second;
  const plan = b.compilePipelines(() => {
    first = b.render3d();
    second = b.computeEx();
    b.env.sgl_retain(9, second);
  });
  b.release(second);
  b.release(first);
  const reused = b.hold(replacement);
  assert.equal(reused, first);
  await plan;
  b.env.sgl_set_pipeline(pass, reused);
  b.env.sgl_set_compute_pipeline(pass, second);
  assert.equal(bound[0], replacement);
  assert.equal(bound[1], retained);
});

test("callback failure restores recording and missing async methods use the synchronous device", async () => {
  const b = pipelines({
    createRenderPipeline: desc => desc.fragment.entryPoint,
    createComputePipeline: desc => desc.compute.entryPoint,
  });
  const bound = [], pass = b.hold({ setPipeline: p => bound.push(p) });
  const error = new Error("Wasm failed");
  await assert.rejects(b.compilePipelines(() => { throw error; }), error);
  b.env.sgl_set_pipeline(pass, b.render());
  const pending = Promise.withResolvers();
  await assert.rejects(b.compilePipelines(() => pending.promise), /synchronous/);
  const [r, c] = await b.compilePipelines(() => [b.mrt(), b.compute()]);
  pending.reject(new Error("late callback failure"));
  b.env.sgl_set_pipeline(pass, r);
  b.env.sgl_set_compute_pipeline(pass, c);
  assert.deepEqual(bound, ["fs", "fs", "cs"]);
});

test("reused render attachments shed resolves, writable depth/stencil and timestamps across pass changes", () => {
  const { env, memory, hold } = setup();
  const passes = [], descriptors = [];
  const encoder = hold({
    beginRenderPass(desc) {
      passes.push(structuredClone(desc));
      descriptors.push(desc.colorAttachments);
      return { end() {} };
    },
  });
  const color = hold("color"), resolve = hold("resolved"), z = hold("depth"), query = hold("clock");
  new BigUint64Array(memory.buffer, 8).set([color, 0n, resolve, 0n]);
  new Uint32Array(memory.buffer, 40).set([0, 1, 0, 0]);
  new Float32Array(memory.buffer, 56).set([0.5, 0.25, 0, 1]);
  new Uint32Array(memory.buffer, 88).set([0, 1, 0, 1, 1, 0]);
  env.sgl_end(env.sgl_begin_render_3d(encoder, 8, 2, 24, 2, 40, 4, 56, 8, z, 88, 6, 0.5, 7, query, -1, 3));
  const first = passes[0];
  assert.equal(first.colorAttachments[0].resolveTarget, "resolved");
  assert.equal(first.colorAttachments[1], null);
  assert.equal(first.depthStencilAttachment.depthClearValue, 0.5);
  assert.equal(first.depthStencilAttachment.stencilStoreOp, "store");
  assert.equal(first.timestampWrites.beginningOfPassWriteIndex, undefined);
  assert.equal(first.timestampWrites.endOfPassWriteIndex, 3);
  assert.equal(descriptors[0][0].view, undefined);

  memory.grow(1);
  new Uint32Array(memory.buffer, 88).set([0, 1, 1]);
  env.sgl_end(env.sgl_begin_render_3d(encoder, 0, 0, 0, 0, 0, 0, 0, 0, z, 88, 3, 0, 0, 0n, -1, -1));
  assert.deepEqual(passes[1].colorAttachments, []);
  const readOnly = passes[1].depthStencilAttachment;
  assert.equal(readOnly.depthReadOnly && readOnly.stencilReadOnly, true);
  assert.equal(readOnly.depthLoadOp, undefined);
  assert.equal(readOnly.stencilStoreOp, undefined);

  new BigUint64Array(memory.buffer, 8).set([resolve, color]);
  new Float32Array(memory.buffer, 56).set([0, 0, 0.75, 1]);
  env.sgl_end(env.sgl_begin_mrt(encoder, 8, 2, 40, 4, 56, 8, 0n, 0, 0));
  assert.equal(descriptors[2], descriptors[0]);
  assert.equal(passes[2].timestampWrites, undefined);
  assert.equal(passes[2].depthStencilAttachment, undefined);
  assert.equal(passes[2].colorAttachments[0].resolveTarget, undefined);
  assert.equal(passes[2].colorAttachments[0].clearValue.b, 0.75);
  assert.equal(passes[2].colorAttachments[1].view, "color");
  env.sgl_end(env.sgl_begin(encoder, color, 0n, 0n, 0, 1, 0n, -1, -1));
  assert.deepEqual(passes[3].colorAttachments[0].clearValue, { r: 0, g: 0, b: 0, a: 0 });
});

test("render and compute offsets use the requested range and follow memory growth", () => {
  const { env, memory, hold } = setup();
  const bindings = [], views = [], timestamps = [];
  const pass = {
    setBindGroup(slot, group, data, start, count) {
      views.push(data);
      bindings.push(Array.from(data.slice(start, start + count)));
    },
    end() {},
  };
  const encoder = hold({
    beginComputePass(desc) {
      timestamps.push(structuredClone(desc.timestampWrites));
      return pass;
    },
  });
  const group = hold({}), query = hold("clock");
  new Uint32Array(memory.buffer, 16).set([256, 512, 768]);
  env.sgl_set_group_dynamic(hold(pass), 0, group, 20, 2);
  const first = env.sgl_begin_compute(encoder, query, 4, -1);
  env.sgl_set_compute_group_dynamic(first, 1, group, 16, 1);
  env.sgl_end_compute(first);
  memory.grow(1);
  new Uint32Array(memory.buffer, 65536)[0] = 1024;
  const next = env.sgl_begin_compute(encoder, 0n, -1, -1);
  env.sgl_set_compute_group_dynamic(next, 1, group, 65536, 1);
  env.sgl_end_compute(next);
  assert.equal(views[0], views[1]);
  assert.deepEqual(bindings, [[512, 768], [256], [1024]]);
  assert.equal(timestamps[0].querySet, "clock");
  assert.equal(timestamps[0].endOfPassWriteIndex, undefined);
  assert.equal(timestamps[1], undefined);
});

test("alternating texture uploads reuse views and read current Wasm bytes", () => {
  const { env, memory, hold } = setup();
  const views = new Set(), samples = [];
  const queue = hold({ writeTexture(_, data) { views.add(data); samples.push(data[0]); } });
  const dst = hold({ format: "rgba8unorm" });
  const bytes = new Uint8Array(memory.buffer);
  for (let i = 0; i < 8; i++) {
    const ptr = i % 2 ? 16 : 8;
    bytes[ptr] = i;
    env.sgl_write_texture(queue, dst, 0, 0, 0, 1, 1, 4, ptr, 4);
  }
  assert.deepEqual(samples, [0, 1, 2, 3, 4, 5, 6, 7]);
  assert.equal(views.size, 2);
});

test("texture copies reuse descriptors, reset origins after readback and keep uploads bounded", () => {
  const { env, memory, hold } = setup();
  const calls = [], sources = [];
  function copy(src, dst, size) {
    sources.push(src);
    calls.push(structuredClone({ src, dst, size }));
  }
  const encoder = hold({ copyTextureToTexture: copy, copyTextureToBuffer: copy });
  const src = hold("source"), dst = hold({ format: "rgba8unorm" }), buffer = hold("readback");
  const pixels = [];
  const queue = hold({ writeTexture(texture, data) { pixels.push(Array.from(data)); } });
  env.sgl_copy_texture_to_buffer(encoder, src, 1, 2, 3, 4, 2, 4, buffer, 256n, 256, 4);
  new Uint8Array(memory.buffer, 8).set([255, 0, 0, 255]);
  env.sgl_write_texture(queue, dst, 5, 6, 0, 1, 1, 4, 8, 4);
  env.sgl_copy_texture(encoder, src, 0, 1, dst, 2, 0, 8, 4, 2);
  memory.grow(1);
  new Uint8Array(memory.buffer, 8).set([0, 0, 255, 255]);
  env.sgl_write_texture(queue, dst, 0, 0, 0, 1, 1, 4, 8, 4);
  assert.deepEqual(pixels, [[255, 0, 0, 255], [0, 0, 255, 255]]);
  assert.equal(sources[0], sources[1]);
  assert.equal(sources[1].texture, undefined);
  assert.deepEqual(calls[0].src.origin, [3, 4, 2]);
  assert.equal(calls[0].dst.offset, 256);
  assert.deepEqual(calls[1].src.origin, [0, 0, 1]);
  assert.deepEqual(calls[1].dst.origin, [0, 0, 0]);
  assert.deepEqual(calls[1].size, [8, 4, 2]);
});
