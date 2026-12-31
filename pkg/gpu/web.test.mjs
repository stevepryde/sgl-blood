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

test("only successful extended compute and 3D raster requests count toward renderer misses", () => {
  const calls = [];
  const b = pipelines({
    createComputePipeline(desc) { calls.push(desc); return {}; },
    createRenderPipeline(desc) { calls.push(desc); return {}; },
  });
  const before = b.env.sgl_pipeline_creations();
  b.render3d();
  b.computeEx();
  // Invalid sample count must be rejected before device creation.
  new Uint32Array(b.memory.buffer, 40)[0] = 3;
  assert.equal(b.render3d(), 0n);
  assert.equal(calls.length, 2);
  assert.equal(b.env.sgl_pipeline_creations() - before, BigInt(calls.length));
  b.render();
  b.compute();
  assert.equal(b.env.sgl_pipeline_creations() - before, 2n);
});

test("identical shader sources share a device module with independent handle lifetimes", () => {
  const { memory, env, hold } = setup();
  const modules = [], used = [];
  function device() {
    return hold({
      createShaderModule(desc) { modules.push(desc); return desc; },
      createPipelineLayout: () => ({}),
      createComputePipeline({ compute }) { used.push(compute.module); return {}; },
    });
  }
  const gpu = device(), other = device(), layout = hold({});
  const code = new TextEncoder().encode("@compute @workgroup_size(1) fn cs() {}");
  new Uint8Array(memory.buffer, 0, code.length).set(code);
  const first = env.sgl_shader(gpu, 0, code.length);
  const second = env.sgl_shader(gpu, 0, code.length);
  assert.notEqual(first, second);
  assert.equal(modules.length, 1);
  env.sgl_release(5, first);
  const third = env.sgl_shader(other, 0, code.length);
  assert.equal(modules.length, 2);
  for (const [d, shader] of [[gpu, second], [other, third]]) {
    env.sgl_compute_pipeline(d, shader, layout, 0n, code.length - 7, 2, 0, 0);
    env.sgl_release(5, shader);
  }
  assert.equal(used[0], modules[0]);
  assert.equal(used[1], modules[1]);
});

test("shader module cache evicts the oldest source at capacity even after a hit", () => {
  const { memory, env, hold } = setup();
  const created = [];
  const gpu = hold({ createShaderModule({ code }) { created.push(code); return {}; } });
  function request(i) {
    const code = new TextEncoder().encode(`const n = ${i};`);
    new Uint8Array(memory.buffer).set(code);
    env.sgl_release(5, env.sgl_shader(gpu, 0, code.length));
  }
  for (let i = 0; i < 128; i++) request(i);
  request(0);
  request(128);
  request(1);
  assert.equal(created.length, 129);
  request(0);
  assert.equal(created.length, 130);
  assert.equal(created.at(-1), created[0]);
});

test("invalid concurrency refuses the plan without locking the bridge", async () => {
  const b = setup();
  for (const concurrency of [0, -1, 1.5, NaN, Infinity]) {
    await assert.rejects(b.compilePipelines(() => assert.fail("plan ran"), { concurrency }), RangeError);
  }
  await b.compilePipelines(() => {});
});

test("render and compute workers share the limit and report each completion", async () => {
  let active = 0, peak = 0;
  async function create() {
    peak = Math.max(peak, ++active);
    await setImmediate();
    active--;
    return {};
  }
  const b = pipelines({ createRenderPipelineAsync: create, createComputePipelineAsync: create });
  const events = [];
  const options = { concurrency: 2, onProgress: (done, total) => events.push([done, total]) };
  await b.compilePipelines(() => {
    b.render();
    b.compute();
    b.mrt();
    b.computeEx();
    b.render3d();
    assert.equal(active, 2);
  }, options);
  assert.equal(peak, 2);
  assert.deepEqual(events, [[0,5],[1,5],[2,5],[3,5],[4,5],[5,5]]);
  events.length = 0;
  await b.compilePipelines(() => {}, options);
  assert.deepEqual(events, [[0,0]]);
});

test("device loss fails running and queued handles without waiting for a stalled pipeline", async () => {
  const loss = Promise.withResolvers();
  let starts = 0;
  const b = pipelines({
    lost: loss.promise,
    createRenderPipelineAsync() { starts++; return new Promise(() => {}); },
  });
  let running, queued;
  const plan = b.compilePipelines(() => {
    running = b.render();
    queued = b.mrt();
  }, { concurrency: 1 });
  loss.resolve({ message: "reset" });
  await assert.rejects(plan, /WebGPU device lost: reset/);
  assert.equal(starts, 1);
  const pass = b.hold({});
  for (const id of [running, queued]) assert.throws(() => b.env.sgl_set_pipeline(pass, id), /failed/);
  await b.compilePipelines(() => {});
});

for (const timing of ["already lost", "same turn", "lost promise rejected"]) {
  test(`device loss beats error pipelines and stops queued work: ${timing}`, async () => {
    const loss = Promise.withResolvers(), first = Promise.withResolvers();
    const events = [], handles = [];
    let starts = 0;
    if (timing === "already lost") {
      loss.resolve({ message: "reset" });
      first.resolve({ invalid: true });
    }
    const b = pipelines({
      lost: loss.promise,
      createRenderPipelineAsync() { starts++; return first.promise; },
    });
    const plan = b.compilePipelines(() => handles.push(b.render(), b.mrt()), {
      concurrency: 1, onProgress: (done, total) => events.push([done, total]),
    });
    if (timing === "lost promise rejected") loss.reject(new Error("reset"));
    if (timing === "same turn") loss.resolve({ message: "reset" });
    if (timing !== "already lost") first.resolve({ invalid: true });
    await assert.rejects(plan, /reset/);
    assert.equal(starts, 1);
    assert.deepEqual(events, [[0, 2]]);
    const pass = b.hold({ setPipeline: () => assert.fail("bound a lost pipeline") });
    for (const id of handles) assert.throws(() => b.env.sgl_set_pipeline(pass, id), /failed/);
  });
}

test("device loss invalidates completed pipelines without touching recycled slots", async () => {
  const loss = Promise.withResolvers(), stalled = Promise.withResolvers();
  const pipeline = {};
  const b = pipelines({
    lost: loss.promise,
    createRenderPipelineAsync: async () => pipeline,
    createComputePipelineAsync: () => stalled.promise,
  });
  let complete, released;
  const plan = b.compilePipelines(() => {
    complete = b.render();
    released = b.mrt();
    b.compute();
  });
  await setImmediate();
  b.release(released);
  const replacement = b.hold(pipeline);
  assert.equal(replacement, released);
  loss.resolve({ reason: "destroyed" });
  await assert.rejects(plan, /destroyed/);
  const bound = [], pass = b.hold({ setPipeline: p => bound.push(p) });
  assert.throws(() => b.env.sgl_set_pipeline(pass, complete), /failed/);
  b.env.sgl_set_pipeline(pass, replacement);
  assert.equal(bound[0], pipeline);
});

for (const source of ["plan", "async plan", "initial progress", "worker progress"]) {
  test(`${source} failure drains in-flight work and abandons queued pipelines`, async () => {
    const started = [], handles = [];
    const b = pipelines({
      createRenderPipelineAsync() {
        const job = Promise.withResolvers();
        started.push(job);
        return job.promise;
      },
    });
    const error = new Error("callback failed");
    const plan = b.compilePipelines(() => {
      for (let i = 0; i < 5; i++) handles.push(b.render());
      if (source === "plan") throw error;
      if (source === "async plan") return Promise.resolve();
    }, {
      concurrency: 2,
      onProgress(done) {
        if (source === "initial progress" || (source === "worker progress" && done === 1)) throw error;
      },
    });
    const rejected = assert.rejects(plan, source === "async plan" ? /synchronous/ : error);
    started[0].resolve({});
    await setImmediate();
    assert.equal(started.length, 2);
    await assert.rejects(b.compilePipelines(() => {}), /in progress/);
    started[1].resolve({});
    await rejected;
    assert.equal(started.length, 2);
    const pass = b.hold({});
    for (const id of handles.slice(2)) assert.throws(() => b.env.sgl_set_pipeline(pass, id), /failed/);
    await b.compilePipelines(() => {});
  });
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
  env.sgl_copy_texture_region(encoder, src, dst, 1, 2, 3, 4, 5, 0, 7);
  env.sgl_copy_texture_region(encoder, src, dst, 1, 2, 3, 4, 5, 6, 0);
  env.sgl_copy_texture_region(encoder, src, dst, 1, 2, 3, 4, 5, 6, 7);
  assert.equal(calls.length, 3);
  assert.deepEqual(calls[2].src.origin, [2, 3, 0]);
  assert.deepEqual(calls[2].dst.origin, [4, 5, 0]);
  assert.deepEqual(calls[2].size, [6, 7, 1]);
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
