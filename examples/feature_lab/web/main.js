// SPDX-License-Identifier: MIT OR Apache-2.0
const $ = selector => document.querySelector(selector);
const params = new URLSearchParams(location.search);
document.body.classList.toggle("embed", params.get("embed") === "1");

const canvas = $("canvas");
const panel = $("#panel");
const tools = $("#tools");
const card = $(".card");
const orbit = $("#orbit");
const sun = $("#sun");
const presets = [...document.querySelectorAll("[data-id]")];
const initial = presets.find(button => button.dataset.id === params.get("preset")) ?? presets[0];

const PRESET_IDS = {
  overview: 0,
  gi: 1,
  ao: 2,
  reflections: 3,
  water: 4,
  fog: 5,
  bloom: 6,
  toon: 7,
  shadows: 8,
  sky: 9,
};
const AA_MODES = { taa: 0, smaa: 1, fsr3: 2, off: 3 };
const FSR_QUALITIES = { native_aa: 0, quality: 1, balanced: 2, performance: 3 };
const SCENE_RESOLUTIONS = { native: 0, "1080p": 1, three_quarter: 2, half: 3 };
const TONE_MODES = { aces: 0, agx: 1, neutral: 2 };
const SSR_MODES = { off: 0, half: 1, full: 2 };
const SSR_METHODS = { crystal: 0, velvet: 1 };
const WSR_MODES = { off: 0, moving: 1, all: 2 };
const PLANAR_MODES = { off: 0, quarter: 1, half: 2, full: 3 };
const GI_QUALITIES = { off: 0, low: 1, medium: 2, high: 3 };
const AO_QUALITIES = { off: 0, low: 1, medium: 2, high: 3, ultra: 4 };
const SHADOW_MODES = { off: 0, low: 1, high: 2 };
const CONTACT_MODES = { off: 0, short: 1, medium: 2, long: 3 };
const CAUSTICS_MODES = { off: 0, low: 1, high: 2 };
const FOG_MODES = { off: 0, low: 1, high: 2 };

const QUALITY_PRESETS = {
  low: {
    scene_resolution: "1080p",
    ssr: "half",
    ssr_method: "crystal",
    wsr: "off",
    planar: "off",
    dynamic_gi: "low",
    ambient_occlusion: "low",
    shadows: "low",
    contact_shadows: "off",
    water_caustics: "low",
    atmosphere: "low",
  },
  balanced: {
    scene_resolution: "1080p",
    ssr: "half",
    ssr_method: "crystal",
    wsr: "moving",
    planar: "half",
    dynamic_gi: "medium",
    ambient_occlusion: "medium",
    shadows: "low",
    contact_shadows: "off",
    water_caustics: "low",
    atmosphere: "low",
  },
  high: {
    scene_resolution: "1080p",
    ssr: "half",
    ssr_method: "crystal",
    wsr: "all",
    planar: "half",
    dynamic_gi: "high",
    ambient_occlusion: "high",
    shadows: "high",
    contact_shadows: "short",
    water_caustics: "high",
    atmosphere: "high",
  },
  ultra: {
    scene_resolution: "native",
    ssr: "full",
    ssr_method: "crystal",
    wsr: "all",
    planar: "full",
    dynamic_gi: "high",
    ambient_occlusion: "ultra",
    shadows: "high",
    contact_shadows: "long",
    water_caustics: "high",
    atmosphere: "high",
  },
};
const FORMAT_CODES = {
  rgba8unorm: 1,
  "rgba8unorm-srgb": 2,
  bgra8unorm: 3,
  "bgra8unorm-srgb": 4,
};

// Resolve asset paths so this page runs both from the sgl-blood repo root
// (/examples/feature_lab/web/) and when bundled into /blood/demos/features/.
const inRepoTree = location.pathname.includes("/examples/feature_lab/web");
const gpuModuleUrl = params.get("gpu") ?? (inRepoTree ? "../../../pkg/gpu/web.mjs" : "./web.mjs");
const wasmUrl = params.get("wasm") ?? (inRepoTree ? "../../../out/feature_lab.wasm" : "./feature_lab.wasm");
const shaderBase = (params.get("shaders") ?? (inRepoTree ? "../../../out" : ".")).replace(/\/$/, "");

let app = null;

if (typeof $("dialog").showModal === "function") {
  $("#licenses").addEventListener("click", event => {
    event.preventDefault();
    $("dialog").showModal();
  });
}
if (!("popover" in HTMLElement.prototype)) {
  const controls = $("#controls");
  function setOpen(open) {
    panel.hidden = !open;
    controls.setAttribute("aria-expanded", String(open));
  }
  setOpen(false);
  controls.addEventListener("click", () => setOpen(panel.hidden));
  document.addEventListener("pointerdown", event => {
    if (!panel.contains(event.target) && event.target !== controls) setOpen(false);
  });
  document.addEventListener("keydown", event => {
    if (event.key === "Escape" && !panel.hidden) {
      setOpen(false);
      controls.focus();
    }
  });
}

function setProgress(fraction, label) {
  $(".card p").textContent = label;
  $("progress").value = fraction;
}

function nextFrame() {
  return new Promise(resolve => requestAnimationFrame(() => resolve()));
}

function applyQualityPreset(name) {
  const preset = QUALITY_PRESETS[name];
  if (!preset) return;
  const el = panel.elements;
  for (const [key, value] of Object.entries(preset)) {
    if (el[key]) el[key].value = value;
  }
}

function defaultQuality() {
  const mobile = matchMedia("(max-width: 900px) and (pointer: coarse)").matches ||
    /iPhone|iPad|iPod|Android/i.test(navigator.userAgent) ||
    (/Macintosh/i.test(navigator.userAgent) && navigator.maxTouchPoints > 1);
  return mobile ? "low" : "high";
}

function matchingQualityPreset() {
  const el = panel.elements;
  for (const [name, preset] of Object.entries(QUALITY_PRESETS)) {
    if (Object.entries(preset).every(([key, value]) => el[key]?.value === value)) {
      return name;
    }
  }
  return "custom";
}

function syncControlStates() {
  const el = panel.elements;
  const ssrOff = el.ssr.value === "off";
  el.fsr_quality.disabled = el.antialiasing.value !== "fsr3";
  el.ssr_method.disabled = ssrOff;
  el.wsr.disabled = ssrOff;
  el.contact_shadows.disabled = el.shadows.value === "off";
  const matched = matchingQualityPreset();
  el.quality.value = matched;
  const customOpt = el.quality.querySelector('option[value="custom"]');
  if (customOpt) customOpt.hidden = matched !== "custom";
}

function configure(event) {
  const el = panel.elements;
  if (event?.target === el.quality) {
    applyQualityPreset(el.quality.value);
  }
  syncControlStates();
  $("output").value = sun.value + "°";
  if (!app) return;
  resize();
  const autoOrbit = orbit.getAttribute("aria-pressed") === "true";
  let flags = 0;
  if (el.bloom.checked) flags |= 1;
  if (el.stylized.checked) flags |= 2;
  if (autoOrbit) flags |= 4;
  app.exports.feature_lab_configure(
    app.handle,
    flags,
    AA_MODES[el.antialiasing.value] ?? 0,
    FSR_QUALITIES[el.fsr_quality.value] ?? 0,
    SCENE_RESOLUTIONS[el.scene_resolution.value] ?? 1,
    TONE_MODES[el.tone_mapping.value] ?? 0,
    SSR_MODES[el.ssr.value] ?? 1,
    SSR_METHODS[el.ssr_method.value] ?? 0,
    WSR_MODES[el.wsr.value] ?? 2,
    PLANAR_MODES[el.planar.value] ?? 2,
    GI_QUALITIES[el.dynamic_gi.value] ?? 3,
    AO_QUALITIES[el.ambient_occlusion.value] ?? 3,
    SHADOW_MODES[el.shadows.value] ?? 2,
    CONTACT_MODES[el.contact_shadows.value] ?? 1,
    CAUSTICS_MODES[el.water_caustics.value] ?? 2,
    FOG_MODES[el.atmosphere.value] ?? 2,
    sun.valueAsNumber,
  );
}

function select(button) {
  for (const item of presets) item.setAttribute("aria-pressed", String(item === button));
  button.scrollIntoView({ block: "nearest", inline: "nearest" });
  const presetId = PRESET_IDS[button.dataset.id] ?? 0;
  sun.value = String(Math.round(app.exports.feature_lab_preset(app.handle, presetId)));
  configure();
}

function move(dx, dy, zoom) {
  if (!app) return;
  if (orbit.getAttribute("aria-pressed") === "true") {
    orbit.setAttribute("aria-pressed", "false");
    configure();
  }
  app.exports.feature_lab_orbit(app.handle, dx, dy, zoom);
}

function bindControls() {
  panel.addEventListener("input", configure);
  presets.forEach(button => button.addEventListener("click", () => select(button)));
  $("#reset").addEventListener("click", () => {
    panel.reset();
    applyQualityPreset(defaultQuality());
    orbit.setAttribute("aria-pressed", "false");
    select(initial);
  });
  orbit.addEventListener("click", () => {
    orbit.setAttribute("aria-pressed", String(orbit.getAttribute("aria-pressed") !== "true"));
    configure();
  });
  const full = $("#full");
  full.hidden = !document.fullscreenEnabled;
  full.addEventListener("click", async () => {
    try {
      if (document.fullscreenElement) await document.exitFullscreen();
      else await document.documentElement.requestFullscreen();
    } catch {
      full.hidden = true;
    }
  });
  document.addEventListener("fullscreenchange", () => {
    full.textContent = document.fullscreenElement ? "Exit fullscreen" : "Fullscreen";
  });

  let last;
  canvas.addEventListener("pointerdown", event => {
    if (!event.isPrimary || event.button !== 0) return;
    canvas.setPointerCapture(event.pointerId);
    last = event;
  });
  canvas.addEventListener("pointermove", event => {
    if (!event.isPrimary || !canvas.hasPointerCapture(event.pointerId)) return;
    move((event.clientX - last.clientX) * 0.006, (event.clientY - last.clientY) * 0.006, 0);
    last = event;
  });
  canvas.addEventListener("wheel", event => {
    if (event.ctrlKey || event.metaKey) return;
    event.preventDefault();
    move(0, 0, Math.max(-0.25, Math.min(0.25, event.deltaY * (event.deltaMode ? 0.035 : 0.001))));
  }, { passive: false });
  canvas.addEventListener("keydown", event => {
    if (event.ctrlKey || event.metaKey || event.altKey) return;
    const delta = {
      ArrowLeft: [0.12, 0, 0], ArrowRight: [-0.12, 0, 0],
      ArrowUp: [0, 0.1, 0], ArrowDown: [0, -0.1, 0],
      "+": [0, 0, -0.12], "=": [0, 0, -0.12], "-": [0, 0, 0.12],
    }[event.key];
    if (delta) {
      event.preventDefault();
      move(...delta);
    }
  });
}

function resize() {
  const { clientWidth: w, clientHeight: h } = $("main");
  const native = panel.elements.scene_resolution?.value === "native";
  const maxW = native ? 3840 : 1920;
  const maxH = native ? 2160 : 1080;
  const scale = Math.min(devicePixelRatio, maxW / Math.max(1, w), maxH / Math.max(1, h));
  const width = Math.max(1, Math.round(w * scale));
  const height = Math.max(1, Math.round(h * scale));
  if (canvas.width !== width || canvas.height !== height) {
    canvas.width = width;
    canvas.height = height;
  }
  if (app && (width !== app.width || height !== app.height)) {
    app.width = width;
    app.height = height;
    app.context.configure({
      device: app.device,
      format: app.format,
      usage: GPUTextureUsage.RENDER_ATTACHMENT,
    });
    app.exports.feature_lab_resize(app.handle, width, height);
  }
}

function destroyApp() {
  if (!app) return;
  const current = app;
  app = null;
  try {
    if (current.handle) current.exports.feature_lab_drop(current.handle);
  } finally {
    if (current.queueId) current.bridge.release(current.queueId);
    if (current.deviceId) current.bridge.release(current.deviceId);
    current.device.destroy();
  }
}

function fallback(title, message, error) {
  if (error) console.error(error);
  destroyApp();
  canvas.hidden = tools.hidden = true;
  card.hidden = false;
  $("progress").hidden = true;
  $(".card h2").textContent = title;
  $(".card p").textContent = message;
}

function showFsrFallback() {
  panel.elements.antialiasing.value = "smaa";
  $('[value="fsr3"]').disabled = true;
  syncControlStates();
}

function frame(now) {
  if (!app) return;
  try {
    if (app.failure) throw app.failure;
    const dt = app.last === null ? 0 : Math.min(0.08, Math.max(0, (now - app.last) * 0.001));
    app.last = now;
    const texture = app.context.getCurrentTexture();
    const targetView = app.bridge.hold(texture.createView());
    const encoder = app.device.createCommandEncoder();
    const commands = app.bridge.hold(encoder);
    let recorded = false;
    let submitted = false;
    let fsrFallback = false;
    try {
      const bits = app.exports.feature_lab_render(app.handle, commands, targetView, dt);
      recorded = (bits & 1) !== 0;
      fsrFallback = (bits & 2) !== 0;
      if (!recorded) throw new Error("sgl.r3d could not record the frame.");
      app.device.queue.submit([encoder.finish()]);
      submitted = true;
    } finally {
      app.bridge.release(commands);
      app.bridge.release(targetView);
      if (recorded) {
        if (!app.exports.feature_lab_settle(app.handle, submitted ? 1 : 0)) {
          throw new Error("sgl.r3d could not settle the frame.");
        }
      }
    }
    if (fsrFallback) showFsrFallback();
    requestAnimationFrame(frame);
  } catch (error) {
    fallback("Rendering stopped", "Reload to restart the courtyard.", error);
  }
}

async function start() {
  if (!navigator.gpu) {
    fallback("WebGPU unavailable", "Open this page in a browser with WebGPU enabled to explore the courtyard.");
    return;
  }
  setProgress(0.04, "Connecting to WebGPU…");
  const adapter = await navigator.gpu.requestAdapter();
  if (!adapter) {
    fallback("WebGPU unavailable", "No compatible WebGPU adapter was found.");
    return;
  }
  const optionalFeatures = ["texture-formats-tier2", "float32-filterable", "depth-clip-control", "subgroups", "shader-f16", "rg11b10ufloat-renderable"];
  const requiredFeatures = optionalFeatures.filter(name => adapter.features.has(name));
  const limitKeys = [
    "maxStorageBufferBindingSize",
    "maxBufferSize",
    "maxColorAttachmentBytesPerSample",
    "maxSampledTexturesPerShaderStage",
    "maxStorageTexturesPerShaderStage",
    "maxStorageBuffersPerShaderStage",
    "maxTextureArrayLayers",
    "maxTextureDimension2D",
    "maxTextureDimension3D",
  ];
  const requiredLimits = {};
  for (const key of limitKeys) {
    if (typeof adapter.limits[key] === "number") requiredLimits[key] = adapter.limits[key];
  }
  const device = await adapter.requestDevice({ requiredFeatures, requiredLimits });

  let failure = null;
  device.addEventListener("uncapturederror", event => {
    failure ??= new Error(event.error.message);
    if (app) app.failure ??= failure;
  });
  device.lost.then(info => {
    failure ??= new Error(`WebGPU device lost: ${info?.message || info?.reason || "unknown"}`);
    if (app) app.failure ??= failure;
  });

  setProgress(0.12, "Loading WebAssembly & shaders…");
  const { loadShaderPacks, webGPU } = await import(gpuModuleUrl);
  const [response, shaders] = await Promise.all([
    fetch(wasmUrl),
    loadShaderPacks(
      `${shaderBase}/r3d.shaders.gz`,
      `${shaderBase}/display.shaders.gz`,
      `${shaderBase}/ao.shaders.gz`,
      `${shaderBase}/sky.shaders.gz`,
      `${shaderBase}/shadows.shaders.gz`,
      `${shaderBase}/fidelity.shaders.gz`,
      `${shaderBase}/post_fx.shaders.gz`,
    ),
  ]);
  if (!response.ok) throw new Error(`${wasmUrl} HTTP ${response.status}`);

  let instance;
  const bridge = webGPU(() => instance.exports.memory, shaders);
  ({ instance } = await WebAssembly.instantiateStreaming(response, { env: bridge.env }));
  const exports = instance.exports;
  exports.__wasm_call_ctors?.();

  const requestedQuality = params.get("quality");
  applyQualityPreset(Object.hasOwn(QUALITY_PRESETS, requestedQuality) ? requestedQuality : defaultQuality());
  const requestedAa = params.get("aa");
  if (Object.hasOwn(AA_MODES, requestedAa)) panel.elements.antialiasing.value = requestedAa;
  syncControlStates();
  resize();
  const preferred = navigator.gpu.getPreferredCanvasFormat();
  const format = preferred.replace(/-srgb$/, "");
  const formatCode = FORMAT_CODES[format] ?? 3;
  const context = canvas.getContext("webgpu");
  if (!context) throw new Error("Failed to acquire WebGPU canvas context.");
  context.configure({
    device,
    format,
    usage: GPUTextureUsage.RENDER_ATTACHMENT,
  });

  setProgress(0.24, "Building the courtyard…");
  await nextFrame();
  const deviceId = bridge.hold(device);
  const queueId = bridge.hold(device.queue);
  const presetId = PRESET_IDS[initial.dataset.id] ?? 0;
  const handle = exports.feature_lab_create(
    deviceId,
    queueId,
    canvas.width,
    canvas.height,
    formatCode,
    presetId,
  );
  if (!handle) {
    bridge.release(queueId);
    bridge.release(deviceId);
    device.destroy();
    throw new Error("Could not initialize the Feature Lab scene.");
  }

  app = {
    device,
    context,
    format,
    bridge,
    exports,
    handle,
    deviceId,
    queueId,
    width: canvas.width,
    height: canvas.height,
    last: null,
    failure,
  };

  initial.setAttribute("aria-pressed", "true");
  sun.value = String(Math.round(exports.feature_lab_preset(handle, presetId)));
  configure();
  setProgress(0.4, "Compiling shaders…");
  await nextFrame();
  const dummyTexture = device.createTexture({
    label: "Feature Lab compile target",
    size: [app.width, app.height],
    format,
    usage: GPUTextureUsage.RENDER_ATTACHMENT,
  });
  const dummyView = bridge.hold(dummyTexture.createView());
  const planCommands = bridge.hold(device.createCommandEncoder());
  try {
    const planBits = await bridge.compilePipelines(
      () => exports.feature_lab_plan(handle, planCommands, dummyView),
      {
        concurrency: 4,
        onProgress(done, total) {
          const frac = total > 0 ? done / total : 0;
          setProgress(0.4 + 0.58 * frac, total > 0 ? `Compiling shaders (${done}/${total})…` : "Compiling shaders…");
        },
      },
    );
    if (!(planBits & 1)) throw new Error("Shader compilation failed.");
    if (planBits & 2) showFsrFallback();
  } finally {
    bridge.release(planCommands);
    bridge.release(dummyView);
    dummyTexture.destroy();
  }
  if (app.failure) throw app.failure;

  setProgress(1, "Ready");
  window.addEventListener("pagehide", destroyApp);
  new ResizeObserver(resize).observe($("main"));
  resize();
  bindControls();
  card.hidden = true;
  canvas.hidden = tools.hidden = false;
  initial.scrollIntoView({ block: "nearest", inline: "nearest" });
  requestAnimationFrame(frame);
}

start().catch(error => {
  const message = /device lost/i.test(error?.message)
    ? "The GPU reset during startup. Reload or try ?quality=low."
    : "Check your WebGPU support and reload the page.";
  fallback("Couldn’t start the lab", message, error);
});
