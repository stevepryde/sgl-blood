# Architecture

SGL for Blood is structured as a layered set of independent Blood packages rather than a monolithic engine. A game imports only the packages it wants and retains ownership of its main loop, window/canvas, device setup, and GPU submission.

---

## Package Layering

```
                    ┌──────────────────────────────────────────┐
                    │         Your Game / Examples             │
                    │  (window, loop, device, queue, submit)   │
                    └──────┬───────────────┬──────────────┬────┘
                           │               │              │
         ┌─────────────────▼──────┐  ┌─────▼─────┐  ┌─────▼──────────────────┐
         │      Rendering         │  │ Gameplay  │  │     Audio & Capture    │
         │  sgl.r3d   sgl.r2d     │  │ sgl.core  │  │  sgl.audio             │
         │  sgl.velox sgl.post_fx │  │ sgl.net   │  │  sgl.capture           │
         │  sgl.display sgl.vfx   │  │ sgl.input │  └────────────────────────┘
         │  sgl.upscale sgl.ao    │  │ sgl.physics
         │  sgl.sky   sgl.shadows │  └───────────┘
         │  sgl.fidelity          │
         └─────┬────────────┬─────┘
               │            │
     ┌─────────▼─────────┐  │
     │ Pure-Blood Assets │  │
     │ sgl.r3d.asset     │  │
     │ gltf  ktx2  bcdec │  │
     │ font  mikktspace  │  │
     │ sgl.anim          │  │
     └───────────────────┘  │
                            ▼
         ┌─────────────────────────────────────────────┐
         │           sgl.gpu  (Driver FFI)             │
         ├────────────────────────┬────────────────────┤
         │ tools/metal (Metal 3)  │ web.mjs (WebGPU)   │
         │ tools/vulkan (1.3)     │ generated WGSL     │
         │ tools/d3d12 (D3D12)    │                    │
         ├────────────────────────┴────────────────────┤
         │    sgl.gpu_mock (recording host, tests)     │
         └─────────────────────────────────────────────┘
```

### Dependency Summary

- **Zero-FFI pure Blood libraries:** `sgl.core`, `sgl.anim`, `sgl.physics`, `sgl.r3d.asset`, `gltf`, `ktx2`, `bcdec`, `font`, `mikktspace`.
- **Capability-based pure Blood:** `sgl.net` (`.Net`, `.Random`, `.Clock`, `.Scheduler`), `sgl.capture` (`.Fs`, `.Process`).
- **Platform-backed subsystems** include [`sgl.host`](../pkg/host/README.md) for native devices and windows, `sgl.input` for gamepads and `sgl.audio` for sound output.
- **GPU packages:** `sgl.gpu` underpins `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.shaders`, `sgl.display`, `sgl.upscale`, `sgl.ao`, `sgl.sky`, `sgl.shadows`, `sgl.vfx`, `sgl.post_fx`, and `sgl.fidelity`.
  - `sgl.r2d` builds on `sgl.gpu`, `sgl.core`, and `font`.
  - `sgl.r3d` builds on `sgl.gpu`, `sgl.core`, `sgl.post_fx`, `sgl.display`, `sgl.upscale`, `sgl.ao`, `sgl.sky`, `sgl.shadows` and `sgl.r3d.asset`. `sgl.upscale` uses `sgl.fidelity` for FSR 3.
  - [`sgl.vfx`](../pkg/vfx/README.md) draws particles and ribbons directly through `sgl.gpu`. It consumes sampled scene depth and can write the reactive mask used by `sgl.upscale`.
  - [`sgl.r3d.asset`](../pkg/r3d_asset/README.md) owns scene data and depends on `sgl.anim`, `gltf`, `ktx2`, `bcdec`, `mikktspace`, `image` and `math`. The renderer converts imported lights and samplers into GPU state.

The [Velox demo](../examples/velox/) shares scene code between WebGPU and native builds.
The browser supplies the GPU handles through Wasm exports. The [native examples](../examples/velox_native/)
and [Thalassa](../examples/thalassa/) use `sgl.host` for device ownership and submission.
Slang generates WGSL for the browser, where the WebGPU examples exercise compilation and readback.

Both renderers and the CPU importer declare `caps: []`. File access is opt-in.
[`sgl.r3d.fs`](../pkg/r3d_fs/README.md) supplies a bounded reader to the CPU importer and can run without a GPU.
[`sgl.r2d.fs`](../pkg/r2d_fs/README.md) calls the renderer's byte APIs and inherits its FFI dependency.
Neither renderer depends on a filesystem package.

[`sgl.anim`](../pkg/anim/README.md) depends only on `math`. It can run on
a headless server or consume the rig imported by `sgl.r3d.asset`. The game passes
joint matrices and morph weights to `Scene.set_instance_deformation`.

### Post-processing

- [`sgl.post_fx`](../pkg/post_fx/README.md) provides shared DiligentFX temporal
  middleware for screen-space reflections (SSR), temporal antialiasing (TAA)
  and blue noise. In `sgl.r3d`, `.Crystal` SSR and `.Taa` share one context per view.
- [`sgl.display`](../pkg/display/README.md) owns the standalone camera and
  display stages for auto exposure, bloom, local exposure, tone mapping, SMAA,
  FSR 1, depth of field and motion blur; `sgl.r3d` delegates those stages to it.
- [`sgl.upscale`](../pkg/upscale/README.md) owns MetalFX and AMD FSR 3 temporal
  upscaling, backed by the standalone AMD FSR 3.1.4 kernels in
  [`sgl.fidelity`](../pkg/fidelity/README.md); `sgl.r3d` delegates `.MetalFx`
  and `.Fsr3` to `sgl.upscale`.
- [`sgl.ao`](../pkg/ao/README.md), [`sgl.sky`](../pkg/sky/README.md),
  [`sgl.shadows`](../pkg/shadows/README.md) and [`sgl.vfx`](../pkg/vfx/README.md)
  provide standalone screen-space ambient occlusion, atmospheric scattering and
  probe filtering, directional/contact shadows, and GPU particles and ribbons
  directly over `sgl.gpu`. `sgl.r3d` delegates AO, sky and directional/contact
  shadows to them, while Velvet SSR remains in [`sgl.r3d`](r3d-pipeline.md).
  These standalone packages accept scene buffers directly, so custom renderers
  can compose them without `sgl.r3d`.

### Custom Game Renderers (Recommended Strategy)

`sgl.r3d.Renderer` is a general-purpose reference renderer that wires every optional stage (DoF, motion blur, outlines, multi-sample accumulation, multi-view render-texture graphs, diagnostic probes, etc.). Production games are encouraged to build a **game-specific custom renderer** that composes only the SGL components they need so the game does not pay for unused passes:

1. **Full-feature custom pipeline (`sgl.r3d.Scene` + `sgl.r3d.low_level` + Layer-2 packages):**
   Reuse `sgl.r3d.Scene` (retained geometry, `.mat.ron` / PBR materials, custom Slang callbacks, skeletal/morph deformation, decals, water/ocean, BVH/TLAS) and compose only the stages the game uses (`PrepareStage`, `DeformStage`, `WaterStage`, `OceanStage`, `DynamicGiStage`, `LocalShadowPool`, `SceneSkyPool`, `RasterStages`, `ReflectionsStage`, `TransparentStage`, `ExposureStage`, `AntialiasingStage`, `HdrEffectStage`, `PostStage`, plus `sgl.shadows`, `sgl.ao`, `sgl.sky`, `sgl.upscale`, `sgl.display`). Drop unused stages (such as DoF, motion blur, outlines, multi-sample accumulation, or multi-view graphs) and apply game-specific fast paths (e.g. skipping water/ocean/sky/HDR stages on levels that do not use them, half-res WSR, and RT-shadow local-caster skips).
2. **Lean zero-`sgl.r3d` pipeline (`sgl.gpu` + Layer-2 packages):**
   For stylized or lean arcade games that do not need `sgl.r3d`'s voxel GI, WSR/TLAS, decals, or water simulation, drive `sgl.gpu` directly alongside standalone Layer-2 packages (`sgl.shadows`, `sgl.ao`, `sgl.sky`, `sgl.vfx`, `sgl.display`, `sgl.upscale`, `sgl.post_fx`). See [`examples/layer2_smoke/main.blood`](../examples/layer2_smoke/main.blood).

Keep one pipeline definition for development, capture and shipping targets. Resolve supported features from the current scene, settings and device. Use the same decisions for loading and drawing. Follow the [frame cost and invalidation guide](r3d-pipeline.md#frame-cost-and-invalidation) when adding a stage.

---

## Ownership & Frame Lifecycle

Every rendering package follows the same explicit ownership boundary:

1. **Host owns the GPU context.** The application selects an adapter, creates the device, queue, targets and command encoders, and controls submission, error handling and buffer mapping.
2. **Opaque handles across `sgl.gpu.Driver`:** Host resources cross into Blood as `u64` handles (native C pointers cast via `uintptr_t`, or `BigInt` slots managed by `pkg/gpu/web.mjs`). `0` denotes an absent optional object. See [`pkg/gpu/README.md`](../pkg/gpu/README.md) and [`pkg/gpu/driver.h`](../pkg/gpu/driver.h).
3. **Linear owners and deterministic teardown:** Scenes, renderers, views, GPU registries, audio outputs, capture writers, and network endpoints are linear owners released explicitly (`Type.release(move x)`). Always release dependent resources before their owning registries or device.
4. **Attempt-based frame settlement:** Renderers with temporal history or simulation state (`sgl.r3d`, `sgl.post_fx`) separate encoding from submission. Call `finish_frame` / `settle(true)` after submitting the encoder, or `discard_frame` / `settle(false)` if the submission is cancelled so temporal history and simulation buffers roll back cleanly.

---

## Shader compilation

Games supply [Slang callbacks](r3d-examples.md#author-a-game-shader),
[Velox styles](../pkg/velox/README.md) or [custom trace stages](r3d-trace.md).
The authoring tools turn these into Blood assets. Slang checks the callback
contract and the tools compute resource bindings, parameter layout and stage
usage. The scene validates the asset against the selected device and inputs.

| Backend | Pipeline source |
| --- | --- |
| WebGPU | The host loads compressed WGSL by package. Custom R3D callbacks link with the browser's shader modules. |
| Metal | The device caches precompiled Metal libraries and specializes functions with the pipeline constants. Slang compiles custom R3D programs on demand. |
| Vulkan | The shared compiler reuses serialized Slang modules, links the selected constants and generates SPIR-V for the requested entry. |
| Direct3D 12 | SPIRV-Cross converts the specialized SPIR-V to HLSL. DXC produces shader model 6.6 DXIL. |

[Shader packs](getting-started.md#building-a-game) keep
the generated code out of the Blood compiler and source control. Layout
changes still have separate entries. Behavior switches share a module.
Native drivers read the linked binary through `sgl_shader_asset`. The browser
supplies the same byte-copy operation from the [WebGPU bridge](../pkg/gpu/web.mjs).
The mock supplies a stand-in without loading a pack.

The game build runs the [Blood generator](../tools/shader_tool/), which caches Slang IR per source tree,
structural defines and compiler version. The Vulkan and Direct3D 12 runtime
shares a bounded in-process cache for self-contained Slang programs.
Raw game sources keep their existing preprocessor behavior. Renderers
own the final pipelines and release them with their device resources.

---

## Headless GPU Testing (`sgl.gpu_mock`)

Because Blood extern services cannot be implemented in pure Blood, GPU-dependent packages (`sgl.r2d`, `sgl.r3d`, `sgl.shaders`, `sgl.display`, `sgl.upscale`, `sgl.ao`, `sgl.sky`, `sgl.shadows`, `sgl.vfx`, `sgl.post_fx`, `sgl.fidelity`) link [`pkg/gpu_mock`](../pkg/gpu_mock/README.md) as a `test_deps` C recording driver. This lets `blood test` validate pass ordering, bindings, indirect draws, compute dispatches, retries, allocation failures, and handle lifetimes without requiring a live GPU or display server.

For actual pixel and depth readback, use the [native GPU scenarios](examples.md#native-3d-examples)
or [WebGPU examples](examples.md#browser-webgpu).

---

## Platform Support & Tracked Limits

| Subsystem | macOS | Linux / Windows | Browser (Wasm + WebGPU) |
| --- | --- | --- | --- |
| Pure Blood (`sgl.core`, `sgl.anim`, `sgl.physics`, `sgl.r3d.asset`, `gltf`, `ktx2`, `bcdec`, `font`, `mikktspace`) | Supported | Supported | Supported |
| Default GPU backend | Metal 3 | Vulkan 1.3 on Linux, Direct3D 12 on Windows | WebGPU (`pkg/gpu/web.mjs`) |
| Native window | AppKit | X11 on Linux, Win32 on Windows | Browser owns the canvas |
| Networking (`sgl.net`) | Supported | Supported | Browser WebSocket bridge (`pkg/net/web.mjs`) |
| Audio output (`sgl.audio`) | AudioToolbox | PulseAudio/PipeWire with ALSA fallback on Linux, WASAPI on Windows | Web Audio (`pkg/audio/web.mjs`) |
| Input (`sgl.input`) | GameController & CoreHaptics | evdev on Linux, XInput on Windows | Gamepad API (`pkg/input/web.mjs`) |
| Capture (`sgl.capture`) | FFmpeg (`libx264`) | FFmpeg (`libx264`) | Config/types portable; encoding is native-only |

The [native shell wrapper](../scripts/sgl-cc) also supports
`SGL_BACKEND=vulkan` on Windows with MinGW.

Hardware ray queries depend on the native backend and adapter. When enabled,
`sgl.r3d` builds acceleration structures after deformation. Its portable BVH
covers rigid geometry outside the TLAS, including on WebGPU and devices
without ray queries. See the [renderer contract](../specs/r3d.md#platform-limits).

For glTF files, use `sgl.r3d.asset.load_slice` with self-contained assets or protect
the asset directory against concurrent changes. Blood lacks
descriptor-relative `openat` in `std.sys.Fs` ([#6](https://github.com/stevepryde/sgl-blood/issues/6)).
