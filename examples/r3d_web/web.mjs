// SPDX-License-Identifier: MIT OR Apache-2.0
import { loadShaderPacks, webGPU } from "../../pkg/gpu/web.mjs";

// Invalid GPU commands may only surface after finish or submit. Check both
// setup and submissions before trusting the result or committing history.
async function checked(device, stage, task) {
  device.pushErrorScope("out-of-memory");
  device.pushErrorScope("validation");
  const messages = [];
  try {
    await task();
  } catch (error) {
    messages.push(error.message);
  }
  for (const error of await Promise.all([device.popErrorScope(), device.popErrorScope()])) {
    if (error) messages.push(error.message || error.constructor.name);
  }
  if (messages.length) throw new Error(`${stage} failed. ${messages.join("\n")}`);
}

// With a 90° vertical field of view, the two tips project onto the quarter
// points. A small region around each should see the lit faces (3–3.6 m)
// or the backdrop. Reversed depth is near / distance, with zero for sky.
function checkFrame(image, depth, moved) {
  function sample(x) {
    let red = 0, blue = 0, z = 0;
    for (let y = image.height / 2 - 4; y < image.height / 2 + 4; y++) {
      for (let i = y * image.width + x - 4; i < y * image.width + x + 4; i++) {
        red += image.data[i * 4];
        blue += image.data[i * 4 + 2];
        z += depth[i];
      }
    }
    return { red: red / 64, blue: blue / 64, depth: z / 64 };
  }
  const left = sample(image.width / 4), right = sample(image.width * 3 / 4);
  const [face, sky] = moved ? [right, left] : [left, right];
  if (!(face.red > face.blue + 50 && face.depth > 0.027 && face.depth < 0.034 &&
        sky.blue > sky.red + 40 && sky.depth === 0)) {
    throw new Error(`Expected a red diamond on the ${moved ? "right" : "left"}. ${JSON.stringify({ left, right })}`);
  }
}

// At f = 96 px, the virtual images (-2,-3,-6) and (3,0,-9)
// project to (128,144) and (192,96). Check the receiver depths too.
function checkReflections(color, depth, world) {
  for (const [cx, cy, z, channel] of [[128, 144, 1 / 30, 0], [192, 96, 0.025, world ? 1 : -1]]) {
    for (let y = cy - 3; y < cy + 3; y++) {
      for (let x = cx - 3; x < cx + 3; x++) {
        const i = y * 320 + x;
        const rgb = color.subarray(i * 4, i * 4 + 3);
        const matches = channel < 0
          ? rgb.every(v => v < 20)
          : rgb[channel] > 165 && rgb.every((v, c) => c === channel || rgb[channel] > v + 55);
        if (!(Math.abs(depth[i] - z) < 0.004 && matches)) {
          throw new Error(`Reflection WSR=${world} at (${x},${y}) RGB ${rgb}, depth ${depth[i]}`);
        }
      }
    }
  }
}

async function run(device) {
  const [response, shaders] = await Promise.all([
    fetch("/out/r3d_web.wasm"),
    loadShaderPacks("/out/r3d.shaders.gz", "/out/display.shaders.gz", "/out/ao.shaders.gz", "/out/sky.shaders.gz", "/out/shadows.shaders.gz", "/out/fidelity.shaders.gz", "/out/post_fx.shaders.gz"),
  ]);
  if (!response.ok) throw new Error(`r3d_web.wasm HTTP ${response.status}. Run scripts/build web from the repository root.`);
  const bridge = webGPU(() => instance.exports.memory, shaders);
  const { instance } = await WebAssembly.instantiateStreaming(response, { env: bridge.env });
  const demo = instance.exports;
  demo.__wasm_call_ctors?.();

  const canvases = document.querySelectorAll("canvas");
  const { width, height } = canvases[0];
  // At 320 pixels both RGBA8 and depth32float rows are 256-byte aligned.
  const bytesPerRow = width * 4, planeBytes = bytesPerRow * height;
  const images = [new ImageData(width, height), new ImageData(width, height)];
  const { hold, release } = bridge;
  const gpu = hold(device), queue = hold(device.queue);
  let target, staging, view, buffer, handle;

  async function capture(moved, warm = false, world = null) {
    const image = images[Number(moved)];
    const encoder = device.createCommandEncoder();
    const commands = hold(encoder);
    let recorded = false, submitted = false;
    try {
      await checked(device, "Frame submission", () => {
        recorded = demo.r3d_render(handle, commands, buffer, bytesPerRow, moved);
        if (!recorded) throw new Error("sgl.r3d could not record the frame and depth copy.");
        encoder.copyTextureToBuffer({ texture: target }, { buffer: staging, bytesPerRow }, [width, height]);
        device.queue.submit([encoder.finish()]);
      });
      submitted = true;
    } finally {
      release(commands);
      if (recorded && !demo.r3d_settle(handle, submitted)) throw new Error("sgl.r3d could not settle the frame.");
    }

    await staging.mapAsync(GPUMapMode.READ);
    try {
      const bytes = staging.getMappedRange();
      const color = new Uint8Array(bytes, 0, planeBytes);
      if (world !== null) return checkReflections(color, new Float32Array(bytes, planeBytes), world);
      if (warm && color.some((v, i) => Math.abs(v - image.data[i]) > 2)) {
        throw new Error("Color changed when rendering the same view after warmup.");
      }
      image.data.set(color);
      checkFrame(image, new Float32Array(bytes, planeBytes), moved);
      if (!warm) canvases[Number(moved)].getContext("2d").putImageData(image, 0, 0);
    } finally {
      staging.unmap();
    }
  }

  try {
    await checked(device, "Scene setup", () => {
      target = device.createTexture({
        format: "rgba8unorm-srgb", size: [width, height],
        usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
      });
      staging = device.createBuffer({
        size: planeBytes * 2, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
      });
      view = hold(target.createView());
      buffer = hold(staging);
    });
    async function prepare(mode) {
      if (handle) demo.r3d_drop(handle);
      handle = 0n;
      await checked(device, "Renderer setup", () => {
        handle = demo.r3d_create(gpu, queue, view, width, height, mode);
        if (!handle) throw new Error("sgl.r3d could not create the scene, renderer or view.");
      });
      await checked(device, "Pipeline planning", async () => {
        // Renderer.compile rolls back its attempt. Never submit this encoder.
        const commands = hold(device.createCommandEncoder());
        try {
          const ok = await bridge.compilePipelines(() => demo.r3d_plan(handle, commands));
          if (!ok) throw new Error("Renderer.compile rejected the scene.");
        } finally {
          release(commands);
        }
      });
    }
    await prepare(0);
    await capture(false);
    await capture(true);
    // Returning from the other side also catches a stale color or depth copy.
    await capture(false, true);
    // An SSR-only control prevents a world hit from hiding a broken screen trace.
    for (const world of [false, true]) {
      await prepare(world ? 2 : 1);
      await capture(false, false, world);
    }
  } finally {
    try {
      if (handle) demo.r3d_drop(handle);
    } finally {
      for (const id of [buffer, view, queue, gpu]) if (id) release(id);
      staging?.destroy();
      target?.destroy();
    }
  }
}

async function main() {
  const adapter = await navigator.gpu?.requestAdapter();
  if (!adapter) throw new Error("WebGPU requires a supported device and HTTPS or localhost.");
  const device = await adapter.requestDevice();
  let failure;
  device.addEventListener("uncapturederror", event => { failure ??= new Error(event.error.message); });
  device.lost.then(info => { failure ??= new Error(`WebGPU device lost: ${info.message || info.reason}`); });
  try {
    await run(device);
    if (failure) throw failure;
  } catch (error) {
    throw failure ?? error;
  } finally {
    device.destroy();
  }
}

const status = document.querySelector("output");
try {
  await main();
  status.hidden = true;
  document.querySelector("main").hidden = false;
  document.documentElement.dataset.result = "pass";
} catch (error) {
  console.error(error);
  status.textContent = error.message;
  document.documentElement.dataset.result = "fail";
}
