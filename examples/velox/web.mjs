// SPDX-License-Identifier: MIT OR Apache-2.0
import { webGPU } from "../../pkg/gpu/web.mjs";
import { validator } from "../../tools/wgsl/web.mjs";

function solid(device, format, texel) {
  const texture = device.createTexture({
    format, size: [1, 1], usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture }, new Uint8Array(texel), {}, [1, 1]);
  return texture.createView();
}

async function run(device) {
  let instance;
  const memory = () => instance.exports.memory;
  const { env, hold, release } = webGPU(memory);
  env.sinf = Math.sin;
  env.cosf = Math.cos;
  env.sgl_validate = await validator("/out/cargo/wasm32-unknown-unknown/release/sgl_wgsl.wasm", memory);
  const response = await fetch("/out/velox.wasm");
  if (!response.ok) throw new Error(`Velox Wasm download failed (HTTP ${response.status})`);
  ({ instance } = await WebAssembly.instantiate(await response.arrayBuffer(), { env }));
  const demo = instance.exports;
  demo.__wasm_call_ctors?.();

  const gpu = hold(device), queue = hold(device.queue);
  const base = hold(solid(device, "rgba8unorm-srgb", [224, 36, 20, 255]));
  const normal = hold(solid(device, "rgba8unorm", [128, 128, 255, 255]));
  const orm = hold(solid(device, "rgba8unorm", [255, 235, 0, 255]));
  const coast = hold(solid(device, "rgba8unorm", [255, 255, 255, 255]));

  // The example owns allocation, submission and readback. No copies into
  // Blood memory are needed for textures, command encoders or GPU results.
  async function capture(renderer, width, height, mode) {
    const bytesPerRow = Math.ceil(width / 64) * 256;
    const target = device.createTexture({
      format: "rgba8unorm", size: [width, height],
      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
    });
    const readback = device.createBuffer({
      size: bytesPerRow * height, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    });
    const encoder = device.createCommandEncoder();
    const commands = hold(encoder), output = hold(target.createView());
    try {
      if (!demo.demo_frame(renderer, queue, commands, output, mode)) throw Error("Encoding failed");
      encoder.copyTextureToBuffer({texture: target}, {buffer: readback, bytesPerRow}, [width, height]);
      device.queue.submit([encoder.finish()]);
      await readback.mapAsync(GPUMapMode.READ);
      const raw = new Uint8ClampedArray(readback.getMappedRange());
      const image = new ImageData(width, height);
      for (let y = 0; y < height; ++y) {
        const row = bytesPerRow * y;
        image.data.set(raw.subarray(row, row + width * 4), y * width * 4);
      }
      return image;
    } finally {
      release(commands);
      release(output);
      readback.destroy();
      target.destroy();
    }
  }

  function checkCard(image, moved) {
    const i = ((image.height >> 1) * image.width + (image.width >> 1)) * 4;
    const red = image.data[i], blue = image.data[i + 2];
    if (moved ? blue <= red : red <= blue) throw Error(`Unexpected center pixel R=${red} B=${blue}`);
  }

  const canvases = document.querySelectorAll("canvas");
  const show = (index, image) => canvases[index].getContext("2d").putImageData(image, 0, 0);
  const renderer = demo.demo_create(gpu, queue, base, normal, orm, 256, 192);
  if (!renderer) throw Error("Velox scene creation failed");
  try {
    const card = await capture(renderer, 256, 192, 0);
    checkCard(card, false);
    show(0, card);
    const warm = await capture(renderer, 256, 192, 3);
    if (warm.data.some((v, i) => v !== card.data[i])) throw Error("Cached frame changed");
    if (!demo.demo_resize(renderer, 137, 99)) throw Error("Resize failed");
    checkCard(await capture(renderer, 137, 99, 0), false);
    if (!demo.demo_resize(renderer, 256, 192)) throw Error("Restore failed");
    const sky = await capture(renderer, 256, 192, 1);
    checkCard(sky, true);
    show(1, sky);
  } finally {
    demo.demo_drop(renderer);
  }

  // A panel 12 metres away and four metres below the reflected eye
  // projects near row 76. Compare a patch to allow for surface ripples.
  async function reflection(enabled) {
    const wet = demo.demo_water(gpu, queue, base, normal, orm, coast, enabled);
    if (!wet) throw Error("Thalassa scene creation failed");
    try {
      const image = await capture(wet, 128, 96, 2);
      checkCard(image, false);
      show(2 + (1 - enabled), image);
      let sum = 0;
      for (let y = 72; y < 80; y++) for (let x = 58; x < 70; x++) {
        const i = (y * image.width + x) * 4;
        sum += image.data[i] - image.data[i + 1];
      }
      return sum / 96;
    } finally {
      demo.demo_drop(wet);
    }
  }
  const reflected = await reflection(1), omitted = await reflection(0);
  if (reflected <= omitted + 10) throw Error(`Missing reflection (${reflected} vs ${omitted})`);
  const neutral = hold(solid(device, "rgba8unorm-srgb", [196, 196, 196, 255]));
  const center = (48 * 128 + 64) * 4;
  const colors = [];
  for (const variant of [0, 1, 2, 3]) {
    const wall = demo.demo_lighting(gpu, queue, neutral, normal, orm, variant);
    if (!wall) throw Error("Lighting scene creation failed");
    try {
      const image = await capture(wall, 128, 96, 4);
      colors.push(image.data.slice(center, center + 3));
      if (variant === 3) {
        const cleared = await capture(wall, 128, 96, 5);
        if (cleared.data[center + 1] <= image.data[center + 1] + 15) {
          throw Error("The wall stayed shadowed after removing the caster");
        }
      }
    } finally {
      demo.demo_drop(wall);
    }
  }
  const [dark, direct, bounce] = colors;
  if (direct[1] <= Math.max(dark[1] + 30, direct[0], direct[2]) ||
      bounce[0] <= Math.max(dark[0] + 30, bounce[1], bounce[2])) {
    throw Error(`Expected green direct and red indirect light, got ${direct} and ${bounce}`);
  }
  for (const id of [gpu, queue, base, normal, orm, coast, neutral]) release(id);
}

async function main() {
  const adapter = await navigator.gpu?.requestAdapter();
  if (!adapter) throw new Error("WebGPU requires a supported device and HTTPS or localhost.");
  const device = await adapter.requestDevice();
  try {
    const failure = new Promise((_, reject) => {
      device.addEventListener("uncapturederror", e => reject(new Error(e.error.message)));
      device.lost.then(info => reject(new Error(`WebGPU device lost: ${info.message}`)));
    });
    await Promise.race([run(device), failure]);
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
