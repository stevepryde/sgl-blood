# AGENTS.md — SGL for Blood

This file is the primary entry point for AI coding agents working **with** or **inside** `sgl-blood`.

> For human-facing overview, see [`README.md`](README.md).
> For the original Rust SGL website and conceptual documentation, see [sgl.inspiredjourneys.dev](https://sgl.inspiredjourneys.dev).

---

## 1. Repository Layout

`workspace.blood` pins **Blood `0.0.25`** and includes `pkg/*` and `examples/*`.

| Path | Contents |
| --- | --- |
| `pkg/*` | 20 Blood packages (`sgl.*` and standalone pure-Blood libraries) |
| `specs/*.md` | Governing behavioral contracts (ownership, invariants, wire formats, limits) |
| `docs/*.md` | Setup, build/example guides, architecture overview and `sgl.r3d` pipeline internals |
| [`examples/`](examples/README.md) | Native `host_smoke` and `gpu_scenarios`, CPU `motion_playback`, browser `r3d_web`, native/browser `velox` and the macOS `thalassa` launcher |
| `tools/metal/` | Direct Objective-C Metal 3 native GPU backend (`libsgl_metal.a`, default on macOS via `scripts/sgl-cc` and `scripts/build`) with offline Slang MSL 3.1 shaders, HW RT (BLAS/TLAS), bindless ray maps, subgroups, binary archive pipeline cache & MetalFX |
| `tools/vulkan/` | Direct C11/C++17 Vulkan 1.3 native GPU backend (`libsgl_vulkan.a`, default on Linux and optional via `SGL_BACKEND=vulkan` on Windows) with Slang SPIR-V (`//sgl:spv`, `//sgl:slang`) + Naga WGSL→SPIR-V, dynamic rendering, sync2, HW RT (`VK_KHR_ray_query`), bindless ray maps & disk pipeline cache |
| `tools/d3d12/` | Direct3D 12 on Windows x64 via `build.ps1` (MSVC, `sgl_wgpu.lib`) or `scripts/sgl-cc` (MinGW, `libsgl_d3d12.a`). Naga WGSL→HLSL, DXC (`dxcompiler.dll` + `dxil.dll`), DXR Tier 1.1, bindless ray maps & disk DXIL cache |
| `tools/wgsl/` | Small Rust/Naga 30 crate (`sgl_wgsl`) exposing C/Wasm FFI for custom game WGSL validation and WGSL→MSL/SPIR-V/HLSL translation |
| `tools/wgpu/` | Rust `wgpu 30` native GPU backend (`libsgl_wgpu.a`, re-exporting `sgl_wgsl`) selected with `SGL_BACKEND=wgpu` in `scripts/sgl-cc` |
| `scripts/` | `sgl-cc` (`BLOOD_CC` wrapper for `sgl.host`), `build` (Velox, Thalassa and WebGPU), `test-web.py`, [motion compiler](scripts/motion_compiler/README.md) |

All build outputs go to `out/` (git-ignored). Local native dependencies (such as the Slang SDK under `.local/slang` and Thalassa assets under `.local/thalassa`) live under `.local/` (git-ignored). No Rust SGL checkout is required.

---

## 2. Verification Commands

Run from the repository root:

```sh
blood pkg fetch                                # Populate the locked dependencies on a new checkout
blood check                                    # Type-check entire workspace
blood lint                                     # Lint entire workspace
blood lint <package-name>                      # Lint one package (e.g. sgl.r3d)
BLOOD_CC="$PWD/scripts/sgl-cc" blood test      # Full suite including sgl.host on macOS/Linux
blood test <package-name>                      # Run one package's tests (e.g. sgl.core)
BLOOD_NO_VERDICT_CACHE=1 blood test <pkg>      # Bypass Blood test verdict cache when needed
```

Use the relevant commands for your platform. Direct backends build the WGSL translator with Cargo by default or accept a [matching archive via `SGL_WGSL_LIB`](tools/wgsl/README.md#direct-native-backends).

```sh
# macOS
tools/metal/build.sh && out/sgl-metal/shader_bridge_test && out/sgl-metal/metal_core_test && out/sgl-metal/metal_accel_test
# Linux
tools/vulkan/build.sh && out/sgl-vulkan/vulkan_core_test && out/sgl-vulkan/vulkan_accel_test
# Rust WGSL validator and optional wgpu backend
export CARGO_TARGET_DIR="$PWD/out/cargo"
cargo test --manifest-path tools/wgsl/Cargo.toml --locked
cargo test --manifest-path tools/wgpu/Cargo.toml -- --nocapture
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked --target wasm32-unknown-unknown
```

For [`sgl.host`](pkg/host/README.md) on macOS (Metal) or Linux (Vulkan), use these commands. Prefix a build with `SGL_BACKEND=wgpu` to select the Rust backend.

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood build host_smoke.main --release -o out/host_smoke
out/host_smoke                  # Headless render and readback
out/host_smoke --window         # Interactive window
BLOOD_CC="$PWD/scripts/sgl-cc" blood build gpu_scenarios.main --release -o out/gpu_scenarios
out/gpu_scenarios
```

For [Windows x64 with MSVC](pkg/host/README.md#windows-x64-with-direct3d-12), leave `BLOOD_CC` unset. Run `blood test` and the native examples in the same PowerShell session after setup.

```powershell
.\tools\d3d12\build.ps1
blood build host_smoke.main --release -o out\host_smoke.exe
.\out\host_smoke.exe
blood build gpu_scenarios.main --release -o out\gpu_scenarios.exe
.\out\gpu_scenarios.exe
```

The [20 GPU scenarios](docs/r3d-examples.md) skip only unsupported FSR 3 and MetalFX cases.
`SGL_D3D12_WARP=1` forces software rendering. [Validation](docs/examples.md#native-3d-examples)
requires the Khronos layer and debug utils for `SGL_VK_VALIDATION=1` or Windows Graphics Tools for `SGL_D3D12_VALIDATION=1`.

For Blood 0.0.25 API & idiom introspection (prefer these over guessing syntax):

```sh
blood guide list                # Language, ownership, effects, ffi, traps, std guides
blood map 'sgl.r3d.*' --sig     # Exact signatures across std & packages
blood show sgl.r3d.Scene        # Definition inspection
```

For Velox, Thalassa and both browser examples, see [setup](docs/getting-started.md).
The Velox C host uses Metal by default on macOS and `wgpu` elsewhere.

```sh
scripts/build native        # Offscreen readback binary -> out/velox
scripts/build window        # macOS Metal window app  -> out/Velox.app
scripts/build thalassa      # macOS Thalassa tour app -> out/Thalassa.app
scripts/build benchmark     # Offscreen GPU benchmark -> out/benchmark
scripts/build web           # out/velox.wasm, out/r3d_web.wasm and WGSL validator
uv run scripts/test-web.py  # Both readbacks in Chrome, add --swiftshader for software rendering
```

---

## 3. Package & Spec Matrix

Always read the package's `README.md` and governing spec in `specs/` before editing or integrating a subsystem.

| Package Name | Path | Docs | Spec | Caps / FFI Needed by Consumer | Notes |
| --- | --- | --- | --- | --- | --- |
| `sgl.core` | `pkg/core` | [README](pkg/core/README.md) | [core.md](specs/core.md) | None | Pure Blood; deterministic across native & wasm32 |
| `sgl.net` | `pkg/net` | [README](pkg/net/README.md) | [netcode.md](specs/netcode.md) | `caps: [.Net, .Random, .Clock, .Scheduler]` (varies by transport) | No FFI; memory, simulated, UDP, WebSocket |
| `sgl.physics` | `pkg/physics` | [README](pkg/physics/README.md) | [physics.md](specs/physics.md) | None | Pure Blood; depends on `sgl.core` & `math` |
| `sgl.input` | `pkg/input` | [README](pkg/input/README.md) | [input.md](specs/input.md) | `allow_ffi: true` (native) | macOS GameController/CoreHaptics, Linux `evdev`+`FF_RUMBLE`, Windows XInput + browser JS bridge |
| `sgl.audio` | `pkg/audio` | [README](pkg/audio/README.md) | [audio.md](specs/audio.md) | `allow_ffi: true` (native) | Headless/offline need no FFI; macOS AudioToolbox, Linux PulseAudio/PipeWire+ALSA, Windows WASAPI + Web Audio |
| `sgl.capture` | `pkg/capture` | [README](pkg/capture/README.md) | [capture.md](specs/capture.md) | `caps: [.Fs, .Process]` | Native FFmpeg (`libx264`) on `PATH`; types are Wasm-portable |
| `sgl.gpu` | `pkg/gpu` | [README](pkg/gpu/README.md) | — | `allow_ffi: true` | `sgl.gpu.Driver` extern service; Direct Metal (`tools/metal`), Direct Vulkan 1.3 (`tools/vulkan`), Direct D3D12 (`tools/d3d12`), Rust `wgpu 30` (`tools/wgpu`) & browser WebGPU (`web.mjs`) backends |
| `sgl.gpu_mock` | `pkg/gpu_mock` | [README](pkg/gpu_mock/README.md) | — | `allow_ffi: true` (`test_deps` only) | Self-contained, dynamically sized headless recording mock for GPU tests |
| `sgl.host` | `pkg/host` | [README](pkg/host/README.md) | — | `allow_ffi: true` (app binaries only) | Pull-based macOS/Linux/Windows native window + headless GPU (`tools/metal` on macOS, `tools/vulkan` on Linux & Windows, `tools/d3d12` on Windows, `tools/wgpu` via `SGL_BACKEND=wgpu`), MetalFX, capture & 4-slot timing host |
| `sgl.r2d` | `pkg/r2d` | [README](pkg/r2d/README.md) | [r2d.md](specs/r2d.md) | `allow_ffi: true`, `caps: [.Fs]` (for file loading) | 2D canvas, sprites, Aseprite, text, lights, shadows, immediate-mode UI |
| `sgl.r3d` | `pkg/r3d` | [README](pkg/r3d/README.md) | [r3d.md](specs/r3d.md) | `allow_ffi: true`, `caps: [.Fs]` (for file loading) | Full retained 3D renderer; see [docs/r3d-pipeline.md](docs/r3d-pipeline.md) for Layers 2a–5c |
| `sgl.velox` | `pkg/velox` | [README](pkg/velox/README.md) | [velox.md](specs/velox.md) | `allow_ffi: true` | Stylized forward renderer with custom WGSL styles |
| `sgl.post_fx` | `pkg/post_fx` | [README](pkg/post_fx/README.md) | [post_fx.md](specs/post_fx.md) | `allow_ffi: true` | Shared post context, blue noise, SSR and TAA |
| `fidelity` | `pkg/fidelity` | [README](pkg/fidelity/README.md) | [fidelity.md](specs/fidelity.md) | `allow_ffi: true` | Standalone AMD FSR 3.1.4 upscaler (note package name is `fidelity`, not `sgl.fidelity`) |
| `gltf` | `pkg/gltf` | [README](pkg/gltf/README.md) | — | None | Pure Blood glTF 2.0 / GLB v2 reader |
| `ktx2` | `pkg/ktx2` | [README](pkg/ktx2/README.md) | — | None | Pure Blood KTX2 reader + bounded Zstd |
| `bcdec` | `pkg/bcdec` | [README](pkg/bcdec/README.md) | — | None | Pure Blood BC1–BC7 block decoder |
| `font` | `pkg/font` | [README](pkg/font/README.md) | — | None | Pure Blood TrueType outline parser & glyph rasterizer |
| `mikktspace` | `pkg/mikktspace` | [README](pkg/mikktspace/README.md) | — | None | Pure Blood MikkTSpace tangent generator |
| `wgsl` | `pkg/wgsl` | [README](pkg/wgsl/README.md) | — | None | Pure Blood headless WGSL diagnostics |

Note the exact package names in `package.blood`: standalone libraries are named `fidelity`, `gltf`, `ktx2`, `bcdec`, `font`, `mikktspace`, and `wgsl` (without a `sgl.` prefix).

---

## 4. Core Conventions & Blood 0.0.25 Rules

Keep these invariants in mind when reading or modifying code in this workspace:

1. **Host owns the loop and GPU lifecycle.** Packages never open windows, create devices/queues, or submit command encoders behind the caller's back. The host owns `device`, `queue`, `encoder`, presentation, submission, error scopes, and buffer mapping.
2. **Linear resource ownership.** Renderers, scenes, views, GPU registries, audio outputs, capture writers, and network handles are linear owners. Release them explicitly (`Type.release(move owner)` or `errdefer Type.release(move owner)`), including on error paths, and release dependents before their underlying device/sources.
3. **Opaque `u64` GPU handles (`sgl.gpu.Driver`).** Handles cross a C FFI boundary natively (`uintptr_t`) or a `BigInt` handle table in Wasm (`pkg/gpu/web.mjs`). Never fabricate handles from data, mix devices, reuse released handles, or pass mismatched object types. `0` means absent/optional.
4. **Frame settlement protocol.** Temporal and retained renderers (`sgl.r3d`, `sgl.post_fx`) distinguish recording from submission. Call `finish_frame` / `settle(true)` only after GPU submission; call `discard_frame` / `settle(false)` when dropping an encoder or rolling back an attempt.
5. **Blood 0.0.25 language specifics.**
   - Traits have pure methods (no effectful trait methods), so native FFI wrappers expose concrete types carrying `needs { ... }`.
   - Closures must be passed inline at the call site where required by Blood's effect/closure rules.
   - Blood has no transparent type aliases (`math.*` types are used directly or via constructors in `sgl.core`).
   - `make_*` is treated as a constructor naming convention by Blood 0.0.25 (e.g., `Pose.convert_to_additive` is used instead of `make_additive`).
   - External services cannot be implemented in pure Blood; headless GPU tests link `pkg/gpu_mock` (`record.c`) via `test_deps`.
6. **Shader validation.** Built-in shaders compile offline via Slang to MSL 3.1 (Direct Metal) and WGSL (WebGPU, `wgpu` and translation to SPIR-V or HLSL). Custom game WGSL for `sgl.velox` and `sgl.r3d` is validated via `tools/wgsl` (Naga 30 + counted-loop analysis). Keep ABI changes synced across `pkg/gpu/driver.h`, `tools/metal/`, `tools/vulkan/`, `tools/d3d12/`, `tools/wgpu/src/`, `pkg/gpu/web.mjs`, `pkg/gpu_mock/record.c`, `tools/wgsl/src/`, and Blood callers.
7. **Licenses & provenance.** Do not move or remove per-package `LICENSE-*.txt` files or `PROVENANCE.md` files; `THIRD_PARTY_NOTICES.txt` and embedded shader/source comments reference them by path.
8. **Zero steady-state per-frame allocations.** Render and other hot paths must allocate neither heap storage nor GPU resources once warmed. Preallocate or pool resources on their owners, clear and reuse scratch vectors, and grow capacity only when enlarging a pool, resizing or reconfiguring. In `sgl.r3d`, use `BytePacker`, `write_stage_words`, `fill_zero_u32` and `view_buffers_into` for reusable uploads and bindings.

---

## 5. Known Platform Limits & Tracked Issues

- **Linux & Windows native gamepads (#4):** Implemented via Linux `evdev` + `FF_RUMBLE` (`pkg/input/linux.c`) and Windows XInput (`pkg/input/win32.c`).
- **Linux & Windows native audio output (#5):** Implemented via Linux PulseAudio/PipeWire with ALSA fallback (`pkg/audio/linux.c`) and Windows WASAPI (`pkg/audio/win32.c`).
- **External glTF directory traversal (symlink TOCTOU):** Blood `0.0.25` lacks descriptor-relative `openat` on `std.sys.Fs` (tracked upstream in `anomalyco/blood#6741`; `std.os.DirFd` / `open_dir_at_nofollow` exists behind `std.os.Libc`); tracked in [#6](https://github.com/stevepryde/sgl-blood/issues/6). Prefer `load_slice` or protected directories.
- **Hardware ray queries / BLAS+TLAS (#7)** depend on native adapter support. The [portable BVH](specs/r3d.md#platform-limits) covers rigid geometry outside the TLAS, including on WebGPU.

---

## 6. Where to Read Next

- Behavioral specs: [`specs/README.md`](specs/README.md)
- Documentation index: [`docs/README.md`](docs/README.md)
- Architecture & package graph: [`docs/architecture.md`](docs/architecture.md)
- `sgl.r3d` internal layers (2a–5c): [`docs/r3d-pipeline.md`](docs/r3d-pipeline.md)
- Building & running examples: [`docs/examples.md`](docs/examples.md)
- [Compile motion clips and run the Blood player](docs/examples.md#motion-playback)
