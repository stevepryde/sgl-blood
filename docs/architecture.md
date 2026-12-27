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
         │  fidelity              │  │ sgl.input │  └────────────────────────┘
         └─────┬────────────┬─────┘  │ sgl.physics
               │            │        └───────────┘
     ┌─────────▼─────────┐  │
     │ Pure-Blood Assets │  │
     │ gltf  ktx2  bcdec │  │
     │ font  mikktspace  │  │
     └───────────────────┘  │
                            ▼
         ┌─────────────────────────────────────────────┐
         │           sgl.gpu  (Driver FFI)             │
         ├────────────────────────┬────────────────────┤
         │ tools/metal (Metal 3)  │ web.mjs (WebGPU)   │
         │ tools/vulkan (1.3)     │ + sgl_wgsl.wasm    │
         │ tools/d3d12 (D3D12)    │   for custom WGSL  │
         │ tools/wgpu  (wgpu 30)  │                    │
         │ + tools/wgsl (Naga 30) │                    │
         ├────────────────────────┴────────────────────┤
         │    sgl.gpu_mock (recording host, tests)     │
         └─────────────────────────────────────────────┘
```

### Dependency Summary

- **Zero-FFI pure Blood libraries:** `sgl.core`, `sgl.physics`, `gltf`, `ktx2`, `bcdec`, `font`, `mikktspace`.
- **Capability-based pure Blood:** `sgl.net` (`.Net`, `.Random`, `.Clock`, `.Scheduler`), `sgl.capture` (`.Fs`, `.Process`).
- **Platform-backed subsystems** include [`sgl.host`](../pkg/host/README.md) for native devices and windows, `sgl.input` for gamepads and `sgl.audio` for sound output.
- **GPU packages:** `sgl.gpu` underpins `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.post_fx`, and `fidelity`.
  - `sgl.r2d` builds on `sgl.gpu`, `sgl.core`, and `font`.
  - `sgl.r3d` builds on `sgl.gpu`, `sgl.core`, `sgl.post_fx`, `fidelity`, `gltf`, `ktx2`, `bcdec`, and `mikktspace`.

---

## Ownership & Frame Lifecycle

Every rendering package follows the same explicit ownership boundary:

1. **Host owns the GPU context.** The application selects an adapter, creates the device, queue, targets and command encoders, and controls submission, error handling and buffer mapping.
2. **Opaque handles across `sgl.gpu.Driver`:** Host resources cross into Blood as `u64` handles (native C pointers cast via `uintptr_t`, or `BigInt` slots managed by `pkg/gpu/web.mjs`). `0` denotes an absent optional object. See [`pkg/gpu/README.md`](../pkg/gpu/README.md) and [`pkg/gpu/driver.h`](../pkg/gpu/driver.h).
3. **Linear owners and deterministic teardown:** Scenes, renderers, views, GPU registries, audio outputs, capture writers, and network endpoints are linear owners released explicitly (`Type.release(move x)`). Always release dependent resources before their owning registries or device.
4. **Attempt-based frame settlement:** Renderers with temporal history or simulation state (`sgl.r3d`, `sgl.post_fx`) separate encoding from submission. Call `finish_frame` / `settle(true)` after submitting the encoder, or `discard_frame` / `settle(false)` if the submission is cancelled so temporal history and simulation buffers roll back cleanly.

---

## Shaders & Custom WGSL Validation (`tools/wgsl`)

The [offline shader build](r3d-examples.md#change-a-built-in-shader) generates
MSL 3.1 for Metal and WGSL for the other backends from Slang sources.
WebGPU and `wgpu` consume WGSL directly. Vulkan translates it to SPIR-V,
and Direct3D 12 translates it to HLSL and compiles it with DXC.

Custom Velox styles and `sgl.r3d` shaders go through [`tools/wgsl`](../tools/wgsl/README.md)
before pipeline creation. Naga 30 and SGL check syntax, types, forbidden declarations,
input binding budgets and loop bounds. Native hosts link this code statically.
Browser hosts that use custom shaders load `sgl_wgsl.wasm`.

---

## Headless GPU Testing (`sgl.gpu_mock`)

Because Blood `0.0.25` extern services cannot be implemented in pure Blood, GPU-dependent packages (`sgl.r2d`, `sgl.r3d`, `sgl.post_fx`, `fidelity`) link [`pkg/gpu_mock`](../pkg/gpu_mock/README.md) as a `test_deps` C recording driver. This lets `blood test` validate pass ordering, bindings, indirect draws, compute dispatches, retries, allocation failures, and handle lifetimes without requiring a live GPU or display server.

For actual pixel and depth readback, use the [native GPU scenarios](examples.md#native-3d-examples)
or [WebGPU examples](examples.md#browser-webgpu).

---

## Platform Support & Tracked Limits

| Subsystem | macOS | Linux / Windows | Browser (Wasm + WebGPU) |
| --- | --- | --- | --- |
| Pure Blood (`sgl.core`, `sgl.physics`, `gltf`, `ktx2`, `bcdec`, `font`, `mikktspace`) | Supported | Supported | Supported |
| Default GPU backend | Metal 3 | Vulkan 1.3 on Linux, Direct3D 12 on Windows | WebGPU (`pkg/gpu/web.mjs`) |
| Native window | AppKit | X11 on Linux, Win32 on Windows | Browser owns the canvas |
| Networking (`sgl.net`) | Supported | Supported | Browser WebSocket bridge (`pkg/net/web.mjs`) |
| Audio output (`sgl.audio`) | AudioToolbox | PulseAudio/PipeWire with ALSA fallback on Linux, WASAPI on Windows | Web Audio (`pkg/audio/web.mjs`) |
| Input (`sgl.input`) | GameController & CoreHaptics | evdev on Linux, XInput on Windows | Gamepad API (`pkg/input/web.mjs`) |
| Capture (`sgl.capture`) | FFmpeg (`libx264`) | FFmpeg (`libx264`) | Config/types portable; encoding is native-only |

The [native shell wrapper](../scripts/sgl-cc) can also select `SGL_BACKEND=wgpu`
on desktop or `SGL_BACKEND=vulkan` on Windows with MinGW.

Hardware ray queries depend on the native backend and adapter. When enabled,
`sgl.r3d` builds acceleration structures after deformation. Its portable BVH
covers rigid geometry outside the TLAS, including on WebGPU and devices
without ray queries. See the [renderer contract](../specs/r3d.md#platform-limits).

For external glTF files, use `load_slice` with self-contained assets or protect
the asset directory against concurrent changes. Blood `0.0.25` lacks
descriptor-relative `openat` in `std.sys.Fs` ([#6](https://github.com/stevepryde/sgl-blood/issues/6)).
