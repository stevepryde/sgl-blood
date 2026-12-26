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
         │ tools/wgpu  (wgpu 30)  │ + sgl_wgsl.wasm    │
         │ + tools/wgsl (Naga 30) │                    │
         ├────────────────────────┴────────────────────┤
         │    sgl.gpu_mock (recording host, tests)     │
         └─────────────────────────────────────────────┘
```

### Dependency Summary

- **Zero-FFI pure Blood libraries:** `sgl.core`, `sgl.physics`, `gltf`, `ktx2`, `bcdec`, `font`, `mikktspace`.
- **Capability-based pure Blood:** `sgl.net` (`.Net`, `.Random`, `.Clock`, `.Scheduler`), `sgl.capture` (`.Fs`, `.Process`).
- **Platform-backed subsystems:** `sgl.input` (macOS GameController/CoreHaptics + browser bridge), `sgl.audio` (headless/offline pure Blood + macOS AudioToolbox + Web Audio).
- **GPU packages:** `sgl.gpu` underpins `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.post_fx`, and `fidelity`.
  - `sgl.r2d` builds on `sgl.gpu`, `sgl.core`, and `font`.
  - `sgl.r3d` builds on `sgl.gpu`, `sgl.core`, `sgl.post_fx`, `fidelity`, `gltf`, `ktx2`, `bcdec`, and `mikktspace`.

---

## Ownership & Frame Lifecycle

Every rendering package follows the same explicit ownership boundary:

1. **Host owns the GPU context:** The application creates the WebGPU adapter, device, queue, surface/targets, and command encoders, and owns queue submission, error scopes, and staging buffer mapping.
2. **Opaque handles across `sgl.gpu.Driver`:** Host resources cross into Blood as `u64` handles (native C pointers cast via `uintptr_t`, or `BigInt` slots managed by `pkg/gpu/web.mjs`). `0` denotes an absent optional object. See [`pkg/gpu/README.md`](../pkg/gpu/README.md) and [`pkg/gpu/driver.h`](../pkg/gpu/driver.h).
3. **Linear owners and deterministic teardown:** Scenes, renderers, views, GPU registries, audio outputs, capture writers, and network endpoints are linear owners released explicitly (`Type.release(move x)`). Always release dependent resources before their owning registries or device.
4. **Attempt-based frame settlement:** Renderers with temporal history or simulation state (`sgl.r3d`, `sgl.post_fx`) separate encoding from submission. Call `finish_frame` / `settle(true)` after submitting the encoder, or `discard_frame` / `settle(false)` if the submission is cancelled so temporal history and simulation buffers roll back cleanly.

---

## Shaders & Custom WGSL Validation (`tools/wgsl`)

All built-in shaders for `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.post_fx`, and `fidelity` are authored in Slang and compiled offline to both **MSL 3.1** (for Direct Metal) and **WGSL** (for WebGPU / `wgpu`), embedded inside their Blood packages.

When a game supplies **custom WGSL** (a Velox style or an `sgl.r3d` material, glow, sky layer, HDR effect, emission, or displacement shader), `sgl.gpu.Driver` routes it through [`tools/wgsl`](../tools/wgsl/README.md) — a small Rust crate wrapping Naga 30 and SGL's counted-loop analysis. It validates syntax, types, forbidden declarations, input binding budgets, and loop bounds before pipelines are created, both on native hosts (`libsgl_wgsl.a`) and in the browser (`sgl_wgsl.wasm`).

---

## Headless GPU Testing (`sgl.gpu_mock`)

Because Blood `0.0.22` extern services cannot be implemented in pure Blood, GPU-dependent packages (`sgl.r2d`, `sgl.r3d`, `sgl.post_fx`, `fidelity`) link [`pkg/gpu_mock`](../pkg/gpu_mock/README.md) as a `test_deps` C recording driver. This lets `blood test` validate pass ordering, bindings, indirect draws, compute dispatches, retries, allocation failures, and handle lifetimes without requiring a live GPU or display server.

---

## Platform Support & Tracked Limits

| Subsystem | macOS | Linux / Windows | Browser (Wasm + WebGPU) |
| --- | --- | --- | --- |
| Pure Blood (`sgl.core`, `sgl.physics`, `gltf`, `ktx2`, `bcdec`, `font`, `mikktspace`) | Supported | Supported | Supported |
| GPU rendering (`sgl.gpu`, `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.post_fx`, `fidelity`) | Supported (Direct Metal 3 default; `SGL_BACKEND=wgpu` optional) | Rust `wgpu 30` backend (`tools/wgpu`) | Supported (`pkg/gpu/web.mjs`) |
| Networking (`sgl.net`) | Supported | Supported | Browser WebSocket bridge (`pkg/net/web.mjs`) |
| Audio (`sgl.audio`) | Headless, offline & CoreAudio/AudioToolbox | Headless & offline (native output tracked in [#5](https://github.com/stevepryde/sgl-blood/issues/5)) | Headless, offline & Web Audio (`pkg/audio/web.mjs`) |
| Input (`sgl.input`) | GameController & CoreHaptics | Tracked in [#4](https://github.com/stevepryde/sgl-blood/issues/4) | Gamepad API (`pkg/input/web.mjs`) |
| Capture (`sgl.capture`) | FFmpeg (`libx264`) | FFmpeg (`libx264`) | Config/types portable; encoding is native-only |

Additional tracked limits:
- **External glTF directory symlink TOCTOU:** [#6](https://github.com/stevepryde/sgl-blood/issues/6) (Blood `0.0.22` lacks descriptor-relative `openat`; use `load_slice` or protected directories).
- **Hardware ray queries / BLAS+TLAS:** [#7](https://github.com/stevepryde/sgl-blood/issues/7) (implemented natively via Direct Metal in `tools/metal` and Rust `wgpu 30` in `tools/wgpu`; `sgl.r3d` automatically falls back to the portable WGSL two-level BVH walker on WebGPU and non-RT devices).
