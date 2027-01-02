# Agent Reference — SGL for Blood

Detailed reference tables moved out of [`AGENTS.md`](../AGENTS.md) so every turn stays lean without losing any technical detail.

---

## 1. Repository Layout

`workspace.blood` pins **Blood `0.0.30`** and includes `pkg/*`, `examples/*` and `tools/notices`.

| Path | Contents |
| --- | --- |
| `pkg/*` | 30 Blood packages (`sgl.*` and standalone pure-Blood libraries) |
| `specs/*.md` | Governing behavioral contracts (ownership, invariants, wire formats, limits) |
| `docs/*.md` | Setup, build/example guides, architecture overview and `sgl.r3d` pipeline internals |
| [`examples/`](../examples/README.md) | Native `host_smoke`, `gpu_scenarios`, `lighting`, `dynamic_gi`, `feature_lab_native`, `velox_native` and `thalassa`, CPU `motion_playback`, browser `r3d_web` and `feature_lab`, shared `velox` scenes and WebGPU exports, and `velox_host` native helpers |
| `tools/metal/` | Direct Objective-C Metal 3 native GPU backend (`libsgl_metal.a`, default on macOS via `scripts/sgl-cc` and `scripts/build`) with precompiled Metal libraries and runtime Slang for custom passes, HW RT (BLAS/TLAS), bindless ray maps, subgroups, binary archive pipeline cache & MetalFX |
| `tools/vulkan/` | Direct C11/C++17 Vulkan 1.3 native GPU backend (`libsgl_vulkan.a`, default on Linux and optional via `SGL_BACKEND=vulkan` on Windows) with Slang SPIR-V (`//sgl:spv`, `//sgl:slang`), dynamic rendering, sync2, HW RT (`VK_KHR_ray_query`), bindless ray maps & disk pipeline cache |
| `tools/d3d12/` | Direct3D 12 on Windows x64 via `build.ps1` (MSVC, `sgl_native.lib`) or `scripts/sgl-cc` (MinGW, `libsgl_d3d12.a`). Slang → SPIR-V → SPIRV-Cross → HLSL, DXC (`dxcompiler.dll` + `dxil.dll`), DXR Tier 1.1, bindless ray maps & disk DXIL cache |
| `tools/slang/` | Shared Slang compiler for native Vulkan and D3D12 pipeline specialization |
| `tools/shader_tool/`, `tools/thalassa_assets/`, `tools/web_test/` | Standalone Blood packages for shaders, tour assets and headless Chrome readbacks |
| `tools/notices/` | Blood CLI to [refresh source licences and generate game notices](licensing.md) |
| `scripts/` | `sgl-cc` (`BLOOD_CC` wrapper for `sgl.host`), `build` (Velox, Thalassa and WebGPU), [motion compiler](../scripts/motion_compiler/README.md) |

All build outputs go to `out/` (git-ignored). Local native dependencies (such as the Slang SDK under `.local/slang` and Thalassa assets under `.local/thalassa`) live under `.local/` (git-ignored). No Rust SGL checkout is required.

---

## 2. Package & Spec Matrix

Always read the package's `README.md` and governing spec in `specs/` before editing or integrating a subsystem.

| Package Name | Path | Docs | Spec | Caps / FFI Needed by Consumer | Notes |
| --- | --- | --- | --- | --- | --- |
| `sgl.core` | `pkg/core` | [README](../pkg/core/README.md) | [core.md](../specs/core.md) | None | Pure Blood; deterministic across native & wasm32 |
| `sgl.anim` | `pkg/anim` | [README](../pkg/anim/README.md) | [anim.md](../specs/anim.md) | None | Pure Blood skeletal animation, IK, spring bones, SGMM motion matching, SGMT actions and `sgl.anim.biped` |
| `sgl.net` | `pkg/net` | [README](../pkg/net/README.md) | [netcode.md](../specs/netcode.md) | `caps: [.Net, .Random, .Clock, .Scheduler]` (varies by transport) | No FFI; memory, simulated, UDP, WebSocket |
| `sgl.physics` | `pkg/physics` | [README](../pkg/physics/README.md) | [physics.md](../specs/physics.md) | None | Pure Blood; depends on `sgl.core` & `math` |
| `sgl.input` | `pkg/input` | [README](../pkg/input/README.md) | [input.md](../specs/input.md) | `allow_ffi: true` (native) | macOS GameController/CoreHaptics, Linux `evdev`+`FF_RUMBLE`, Windows XInput + browser JS bridge |
| `sgl.audio` | `pkg/audio` | [README](../pkg/audio/README.md) | [audio.md](../specs/audio.md) | `allow_ffi: true` (native) | Headless/offline need no FFI; macOS AudioToolbox, Linux PulseAudio/PipeWire+ALSA, Windows WASAPI + Web Audio |
| `sgl.capture` | `pkg/capture` | [README](../pkg/capture/README.md) | [capture.md](../specs/capture.md) | `caps: [.Fs, .Process]` | Native FFmpeg (`libx264`) on `PATH`; types are Wasm-portable |
| `sgl.gpu` | `pkg/gpu` | [README](../pkg/gpu/README.md) | — | `allow_ffi: true` | `sgl.gpu.Driver` extern service; Direct Metal (`tools/metal`), Direct Vulkan 1.3 (`tools/vulkan`), Direct D3D12 (`tools/d3d12`) & browser WebGPU (`web.mjs`) backends |
| `sgl.gpu_mock` | `pkg/gpu_mock` | [README](../pkg/gpu_mock/README.md) | — | `allow_ffi: true` (`test_deps` only) | Self-contained, dynamically sized headless recording mock for GPU tests |
| `sgl.host` | `pkg/host` | [README](../pkg/host/README.md) | — | `allow_ffi: true` (app binaries only) | Pull-based macOS/Linux/Windows native window + headless GPU (`tools/metal` on macOS, `tools/vulkan` on Linux & Windows, `tools/d3d12` on Windows), MetalFX, capture & 4-slot timing host |
| `sgl.r2d` | `pkg/r2d` | [README](../pkg/r2d/README.md) | [r2d.md](../specs/r2d.md) | `allow_ffi: true`, `caps: []` | 2D canvas, sprites, Aseprite, text, lights, shadows, immediate-mode UI |
| `sgl.r3d` | `pkg/r3d` | [README](../pkg/r3d/README.md) | [r3d.md](../specs/r3d.md) | `allow_ffi: true`, `caps: []` | Retained 3D renderer and `sgl.r3d.low_level` toolkit. See [docs/r3d-pipeline.md](r3d-pipeline.md) for Layers 2a–5c |
| `sgl.r3d.asset` | `pkg/r3d_asset` | [README](../pkg/r3d_asset/README.md) | [r3d.md](../specs/r3d.md) | None | CPU scene import, material and mesh data, images, mips, rigs and external URI readers |
| `sgl.r3d.fs` | `pkg/r3d_fs` | [README](../pkg/r3d_fs/README.md) | [r3d.md](../specs/r3d.md) | `caps: [.Fs]` | Bounded glTF and image file loading, no GPU or FFI |
| `sgl.r2d.fs` | `pkg/r2d_fs` | [README](../pkg/r2d_fs/README.md) | [r2d.md](../specs/r2d.md) | `caps: [.Fs]`, `allow_ffi: true` | Disk textures, sheets, fonts and PNG output via `sgl.r2d` |
| `sgl.velox` | `pkg/velox` | [README](../pkg/velox/README.md) | [velox.md](../specs/velox.md) | `allow_ffi: true` | Stylized forward renderer with custom Slang styles |
| `sgl.shaders` | `pkg/shaders` | [README](../pkg/shaders/README.md) | [shaders.md](../specs/shaders.md) | `allow_ffi: true`, `caps: []` | Verified Slang shading/math include library (`<sgl/...>`) and standalone multi-backend `Module` selector |
| `sgl.display` | `pkg/display` | [README](../pkg/display/README.md) | [display.md](../specs/display.md) | `allow_ffi: true`, `caps: []` | Standalone Layer-2 camera & display post-processing stack (exposure, motion blur, DoF, bloom, local exposure, tone map, SMAA, FSR 1) |
| `sgl.upscale` | `pkg/upscale` | [README](../pkg/upscale/README.md) | [upscale.md](../specs/upscale.md) | `allow_ffi: true`, `caps: []` | Temporal upscaling with FSR 3 and MetalFX |
| `sgl.ao` | `pkg/ao` | [README](../pkg/ao/README.md) | [ao.md](../specs/ao.md) | `allow_ffi: true`, `caps: []` | Screen-space ambient occlusion and temporal visibility |
| `sgl.sky` | `pkg/sky` | [README](../pkg/sky/README.md) | [sky.md](../specs/sky.md) | `allow_ffi: true`, `caps: []` | Atmospheric scattering, sky backgrounds and probe filtering |
| `sgl.shadows` | `pkg/shadows` | [README](../pkg/shadows/README.md) | [shadows.md](../specs/shadows.md) | `allow_ffi: true`, `caps: []` | Directional cascades and screen-space contact shadows |
| `sgl.vfx` | `pkg/vfx` | [README](../pkg/vfx/README.md) | [vfx.md](../specs/vfx.md) | `allow_ffi: true`, `caps: []` | GPU particles and ribbon trails with origin rebasing and reactive output |
| `sgl.post_fx` | `pkg/post_fx` | [README](../pkg/post_fx/README.md) | [post_fx.md](../specs/post_fx.md) | `allow_ffi: true` | Shared DiligentFX temporal middleware for SSR (`.Crystal` in `sgl.r3d`), TAA (`.Taa`) and blue noise |
| `sgl.fidelity` | `pkg/fidelity` | [README](../pkg/fidelity/README.md) | [fidelity.md](../specs/fidelity.md) | `allow_ffi: true` | Standalone AMD FSR 3.1.4 temporal upscaler |
| `gltf` | `pkg/gltf` | [README](../pkg/gltf/README.md) | — | None | Pure Blood glTF 2.0 / GLB v2 reader |
| `ktx2` | `pkg/ktx2` | [README](../pkg/ktx2/README.md) | — | None | Pure Blood KTX2 reader + bounded Zstd |
| `bcdec` | `pkg/bcdec` | [README](../pkg/bcdec/README.md) | — | None | Pure Blood BC1–BC7 block decoder |
| `font` | `pkg/font` | [README](../pkg/font/README.md) | — | None | Pure Blood TrueType outline parser & glyph rasterizer |
| `mikktspace` | `pkg/mikktspace` | [README](../pkg/mikktspace/README.md) | — | None | Pure Blood MikkTSpace tangent generator |

`sgl.display` owns auto exposure, bloom, local exposure, tone mapping, SMAA, FSR 1, depth of field and motion blur, and `sgl.r3d` delegates those stages to it. `sgl.upscale` owns MetalFX and FSR 3 integration. `sgl.ao`, `sgl.sky` and `sgl.shadows` own visibility, atmosphere and directional shadow passes. Velvet SSR remains in `sgl.r3d`.

---

## 3. Extended Verification, Sanitizer & Multi-Platform Commands

### Nightly hardening (sanitizers, guard pages, fuzzing)
Tape tests require the VM, so select native tests from Blood's inventory for sanitizers and guard pages:

```bash
set -eo pipefail
blood test sgl.core gltf ktx2 bcdec font sgl.physics sgl.net sgl.capture --engine vm -k fuzz --fuzz 30s

native_tests() {
  local mode=$1
  shift
  blood test "$@" --all-reaching --list --json |
    jq -ej '.choices[] | select(.engine == "native") | .name + "\u0000"' |
    xargs -0 -r blood test --all-reaching "$mode"
}

native_tests --asan sgl.gpu_mock sgl.audio sgl.input sgl.display sgl.upscale sgl.ao sgl.sky sgl.shadows sgl.shaders sgl.net sgl.post_fx sgl.r2d sgl.r2d.fs sgl.r3d sgl.r3d.asset sgl.r3d.fs sgl.fidelity sgl.core sgl.anim sgl.physics sgl.capture gltf ktx2 bcdec font sgl.vfx
native_tests --ubsan sgl.gpu_mock sgl.audio sgl.input sgl.display sgl.upscale sgl.ao sgl.sky sgl.shadows sgl.shaders sgl.post_fx sgl.r2d sgl.r2d.fs sgl.r3d sgl.r3d.asset sgl.r3d.fs sgl.anim sgl.fidelity sgl.vfx
native_tests --tsan sgl.net sgl.audio sgl.capture sgl.input sgl.display sgl.upscale sgl.ao sgl.sky sgl.shadows sgl.shaders sgl.vfx
native_tests --guard=underflow sgl.gpu_mock sgl.audio sgl.input sgl.display sgl.upscale sgl.ao sgl.sky sgl.shadows sgl.shaders sgl.post_fx sgl.r2d sgl.r2d.fs sgl.r3d sgl.r3d.asset sgl.r3d.fs sgl.anim sgl.net gltf ktx2 bcdec font sgl.vfx
```

### Native backend, shader tool, motion compiler & Windows commands

```sh
# macOS Metal backend tests
tools/metal/build.sh && out/sgl-metal/shader_bridge_test && out/sgl-metal/metal_core_test && out/sgl-metal/metal_accel_test
# Linux Vulkan backend tests
tools/vulkan/build.sh && out/sgl-vulkan/vulkan_core_test && out/sgl-vulkan/vulkan_accel_test
# Slang authoring and callback tests
(cd tools/shader_tool && BLOOD_NO_VERDICT_CACHE=1 blood test)
# Offline motion compiler and trainer tests
(cd scripts/motion_compiler && blood test)
# Native host smoke & GPU scenarios
BLOOD_CC="$PWD/scripts/sgl-cc" blood build host_smoke.main --release -o out/host_smoke
out/host_smoke                  # Headless render and readback (--window for interactive)
SGL_SHADER_EXAMPLES=1 BLOOD_CC="$PWD/scripts/sgl-cc" blood build gpu_scenarios.main --release -o out/gpu_scenarios
out/gpu_scenarios               # --smoke for a short run, --list for case IDs, --filter <case>
# Velox, Thalassa, Benchmark & WebGPU
scripts/build native            # -> out/velox
scripts/build window            # -> out/Velox.app (macOS) or out/velox_window
scripts/build thalassa          # -> out/Thalassa.app (macOS) or out/thalassa
scripts/build benchmark         # -> out/benchmark
scripts/build web               # Velox, R3D and Feature Lab Wasm + WebGPU packs
(cd tools/web_test && blood build web_test.main -o ../../out/web_test) && out/web_test
```

Windows x64 with MSVC (leave `BLOOD_CC` unset; `SGL_D3D12_WARP=1` for software; `SGL_VK_VALIDATION=1` / `SGL_D3D12_VALIDATION=1` for validation):

```powershell
.\tools\d3d12\build.ps1
blood build host_smoke.main --release -o out\host_smoke.exe && .\out\host_smoke.exe
blood build gpu_scenarios.main --release -o out\gpu_scenarios.exe && .\out\gpu_scenarios.exe
```

---

## 4. Blood 0.0.30 Specifics & Platform Limits

- Traits have pure methods (no effectful trait methods), so native FFI wrappers expose concrete types carrying `needs { ... }`.
- Closures must be passed inline at the call site where required by Blood's effect/closure rules.
- Blood has no transparent type aliases (`math.*` types are used directly or via constructors in `sgl.core`).
- `make_*` is a constructor naming convention in Blood 0.0.30 (e.g., `Pose.convert_to_additive` instead of `make_additive`).
- External services cannot be implemented in pure Blood; headless GPU tests link `pkg/gpu_mock` (`record.c`) via `test_deps`.
- In `match`, `is`, `let`, and `catch` patterns, `{ CONST }` always binds a local; write `{ CONST: CONST }` to match a const or unit variant.
- Repeat-fill constructors (`std.Vec.filled` etc.) require `T: std.Clone`.
- Root `Grant` entries require `source: .Blood` or `source: .Git { url, path? }`. Root `Grant` `via` hops must own locked revisions; parents forwarding `allow_ffi: true` must hold `allow_ffi: true`.
- `pub impl` is rejected; `priv impl` with an all-public head is rejected — write a bare `impl`, and omit `pub`/`priv` on `impl` methods or `layer` operations. Root-namespace test titles must not start with `~impl:`.
- Native FFI manifests use `Ffi.links` with optional `target` selectors (`macos`, `linux`, `windows`). Run `blood rewrite --pass ffi-links --apply` for legacy OS sections.
- `std.sys.Poller` is move-only (share wakeups via `Poller.waker` / `Waker.share`).
- Do not rebind a lent local while an inline slot borrow derived from it is still live (including across sibling call arguments); returning or storing a `view buf<T>` from a lent local triggers `view_escapes`.
- TLS/crypto capabilities: Blood 0.0.30 ships `tls.Disabled`, `tls.awslc` (`tls.awslc.Sys` / `tls.awslc.Live`), and `tls.Unaudited` (never ship). `crypto.awslc` Dep/Grant entries need `caps: [.Random]`. This workspace does not perform TLS.
- **Known platform limits:**
  - Linux & Windows native gamepads (#4: `pkg/input/{linux,win32}.c`) and audio (#5: `pkg/audio/{linux,win32}.c`) implemented.
  - External glTF symlink TOCTOU (#6 / `anomalyco/blood#6741`): prefer `sgl.r3d.asset.load_slice`, caller-controlled `load_with_reader`, or protected dirs.
  - Non-Windows AArch64 Clang floor: Apple Clang 17+ or upstream Clang 18+ (Windows/x86_64 keep Clang 16+).
  - Hardware ray queries / BLAS+TLAS (#7) depend on native adapter support; [portable BVH](../specs/r3d.md#platform-limits) covers rigid geometry including WebGPU.
