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
         │ tools/vulkan (1.3)     │ generated WGSL     │
         │ tools/d3d12 (D3D12)    │                    │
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

## Shader compilation

Games supply [Slang callbacks](r3d-examples.md#author-a-game-shader),
[Velox styles](../pkg/velox/README.md) or [custom trace stages](r3d-trace.md).
The authoring tools turn these into Blood assets. Slang checks the callback
contract and the tools compute resource bindings, parameter layout and stage
usage. The scene validates the asset against the selected device and inputs.

| Backend | Pipeline source |
| --- | --- |
| WebGPU | Slang-generated WGSL. Custom R3D callbacks link with the browser's shader modules. |
| Metal | Generated MSL 3.1 for built-ins and Velox. Slang compiles custom R3D programs on demand. |
| Vulkan | The shared Slang compiler specializes the selected entry and produces SPIR-V. |
| Direct3D 12 | SPIRV-Cross converts the specialized SPIR-V to HLSL. DXC produces shader model 6.6 DXIL. |

The renderer caches the resulting pipelines. [Regenerate built-ins](r3d-examples.md#change-a-built-in-shader)
after editing their Slang sources. The browser needs only the Blood Wasm
module and [WebGPU bridge](../pkg/gpu/web.mjs).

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

The [native shell wrapper](../scripts/sgl-cc) also supports
`SGL_BACKEND=vulkan` on Windows with MinGW.

Hardware ray queries depend on the native backend and adapter. When enabled,
`sgl.r3d` builds acceleration structures after deformation. Its portable BVH
covers rigid geometry outside the TLAS, including on WebGPU and devices
without ray queries. See the [renderer contract](../specs/r3d.md#platform-limits).

For external glTF files, use `load_slice` with self-contained assets or protect
the asset directory against concurrent changes. Blood `0.0.25` lacks
descriptor-relative `openat` in `std.sys.Fs` ([#6](https://github.com/stevepryde/sgl-blood/issues/6)).
