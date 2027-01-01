# AGENTS.md — SGL for Blood

This file is the primary entry point for AI coding agents working **with** or **inside** `sgl-blood`.

> For human-facing overview, see [`README.md`](README.md).
> For the original Rust SGL website and conceptual documentation, see [sgl.inspiredjourneys.dev](https://sgl.inspiredjourneys.dev).

## Repository tooling

Write all new repository tools and their tests in Blood. Use Blood when
replacing existing tools. Tools may invoke external programs such as Git and native compilers
directly through `std.sys.Process`.

## Hard rule — never let experiments drive the design

**Never let experiments drive the design.** Before experimenting, state the
required behavior, the underlying model, the invariants it must preserve and
the simplest architecture that satisfies them. Start from first principles
and established practice. For a port, trace the reference implementation
end to end and explain any deliberate departure.

Use experiments to isolate a defect, falsify a hypothesis or verify a
design. State the prediction and an independent way to tell if it is wrong.
If the evidence contradicts the model, stop patching. Revisit the assumptions
and design before changing the implementation. Never accumulate special cases,
tuned constants or extra passes because individual experiments looked better.

Before shipping, review the whole path again from first principles. Remove
experimental machinery and any complexity that the design cannot justify.
Verify the result on isolated cases and the real workload, including cases
outside the original failure.

### First-principles architecture & review workflow

Protect output quality first—never weaken review rigor or reasoning effort in
ways that cause extra rework rounds:

1. **Direct Implementer vs. Design Gate:**
   - For **complex rendering, shader, GPU math, ABI, physics, or multi-subsystem
     architecture**, run a pre-coding **Design Gate (`gemini-4-carbon` at `high`,
     or `gpt-6.3-astra` at `high`/`xhigh`)** to pin down the mathematical model,
     invariants, and a **numbered contract checklist (3–6 items per pass)**.
   - For **routine package wiring, non-math plumbing, or well-specified fixes**,
     implement directly in one warm session without an extra coordinator hop.
   - Keep **`high` effort** for complex Blood renderer/shader/engine
     implementation; use `medium` only for straightforward, well-specified
     plumbing (or `gpt-6.2-sol` at `medium` for tightly-scoped mechanical
     checklists), and escalate immediately to `high` on any non-obvious failure.
2. **100% Verbatim Handover + Completion Matrix:**
   - Save the architect's or reviewer's **exact, verbatim** contract, math, and
     blockers to a `.md` file and pass that file path directly—**never summarize
     or paraphrase**.
   - Before declaring an implementation or remediation pass done, the implementer
     must emit a **Completion Matrix** mapping every numbered requirement
     `#1..#N` → exact `file:line` → exact test/assertion name (or `BLOCKED`), so
     nothing is silently dropped before review.
3. **Mandatory Fresh-Context Adversarial Review & Delta Re-Review until `APPROVE`:**
   - For non-trivial rendering, shader, physics, netcode, or engine changes, run
     a **fresh, zero-history adversarial reviewer at `high` effort** (`Carbon`
     for core GPU/shader/math/ABI/parity work; cross-model `Astra` ↔ `Neon` for
     non-math engine work) scoped to the exact diff range and target files—probing
     Slang↔WGSL parity, fast-math/precision edge cases, boundary clamping,
     loop/step suprema, steady-state allocations, and test falsifiability.
   - After fixing any blockers, **always run a fresh delta re-review until
     verdict is `APPROVE`**. On any unexpected failure, stop and report the exact
     measurement instead of weakening assertions or improvising patches.

---

## 1. Repository Layout

`workspace.blood` pins **Blood `0.0.30`** and includes `pkg/*`, `examples/*` and `tools/notices`.

| Path | Contents |
| --- | --- |
| `pkg/*` | 30 Blood packages (`sgl.*` and standalone pure-Blood libraries) |
| `specs/*.md` | Governing behavioral contracts (ownership, invariants, wire formats, limits) |
| `docs/*.md` | Setup, build/example guides, architecture overview and `sgl.r3d` pipeline internals |
| [`examples/`](examples/README.md) | Native `host_smoke`, `gpu_scenarios`, `lighting`, `dynamic_gi`, `feature_lab_native`, `velox_native` and `thalassa`, CPU `motion_playback`, browser `r3d_web` and `feature_lab`, shared `velox` scenes and WebGPU exports, and `velox_host` native helpers |
| `tools/metal/` | Direct Objective-C Metal 3 native GPU backend (`libsgl_metal.a`, default on macOS via `scripts/sgl-cc` and `scripts/build`) with precompiled Metal libraries and runtime Slang for custom passes, HW RT (BLAS/TLAS), bindless ray maps, subgroups, binary archive pipeline cache & MetalFX |
| `tools/vulkan/` | Direct C11/C++17 Vulkan 1.3 native GPU backend (`libsgl_vulkan.a`, default on Linux and optional via `SGL_BACKEND=vulkan` on Windows) with Slang SPIR-V (`//sgl:spv`, `//sgl:slang`), dynamic rendering, sync2, HW RT (`VK_KHR_ray_query`), bindless ray maps & disk pipeline cache |
| `tools/d3d12/` | Direct3D 12 on Windows x64 via `build.ps1` (MSVC, `sgl_native.lib`) or `scripts/sgl-cc` (MinGW, `libsgl_d3d12.a`). Slang → SPIR-V → SPIRV-Cross → HLSL, DXC (`dxcompiler.dll` + `dxil.dll`), DXR Tier 1.1, bindless ray maps & disk DXIL cache |
| `tools/slang/` | Shared Slang compiler for native Vulkan and D3D12 pipeline specialization |
| `tools/shader_tool/`, `tools/thalassa_assets/`, `tools/web_test/` | Standalone Blood packages for shaders, tour assets and headless Chrome readbacks |
| `tools/notices/` | Blood CLI to [refresh source licences and generate game notices](docs/licensing.md) |
| `scripts/` | `sgl-cc` (`BLOOD_CC` wrapper for `sgl.host`), `build` (Velox, Thalassa and WebGPU), [motion compiler](scripts/motion_compiler/README.md) |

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

Nightly hardening (Bash with jq). Tape tests require the VM, so select native tests from Blood's inventory for sanitizers and guard pages.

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

Install the [Slang SDK and platform dependencies](docs/getting-started.md#2-slang-shaders) for the selected backend.

```sh
# macOS
tools/metal/build.sh && out/sgl-metal/shader_bridge_test && out/sgl-metal/metal_core_test && out/sgl-metal/metal_accel_test
# Linux
tools/vulkan/build.sh && out/sgl-vulkan/vulkan_core_test && out/sgl-vulkan/vulkan_accel_test
# Slang authoring and callback tests
(cd tools/shader_tool && BLOOD_NO_VERDICT_CACHE=1 blood test)
# Offline motion compiler and trainer tests
(cd scripts/motion_compiler && blood test)
```

For [`sgl.host`](pkg/host/README.md) on macOS (Metal) or Linux (Vulkan), use these commands.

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

The [GPU suite](examples/gpu_scenarios/README.md) runs every case by default.
Use `--smoke` for the software GPU checks in CI, `--list` to see case IDs and
`--filter post_wetness` to isolate a regression. Only unsupported FSR 3,
MetalFX and hardware ray query cases can skip.
`SGL_D3D12_WARP=1` forces software rendering. [Validation](docs/examples.md#native-3d-examples)
requires the Khronos layer and debug utils for `SGL_VK_VALIDATION=1` or Windows Graphics Tools for `SGL_D3D12_VALIDATION=1`.

For Blood 0.0.30 API & idiom introspection (prefer these over guessing syntax):

```sh
blood guide list                # Language, ownership, effects, ffi, traps, std guides
blood map 'sgl.r3d.*' --sig     # Exact signatures across std & packages
blood show sgl.r3d.Scene        # Definition inspection
```

For Velox, Thalassa and WebGPU, see [setup](docs/getting-started.md) and [examples](docs/examples.md).
The native Blood examples use `sgl.host` and `scripts/sgl-cc` for Metal on macOS, Vulkan on Linux and Direct3D 12 or Vulkan on Windows with MinGW.

```sh
scripts/build native        # Offscreen readback binary -> out/velox
scripts/build window        # out/Velox.app on macOS, out/velox_window elsewhere
scripts/build thalassa      # out/Thalassa.app on macOS, out/thalassa elsewhere
scripts/build benchmark     # Offscreen GPU benchmark -> out/benchmark
scripts/build web           # Velox, R3D and Feature Lab Wasm and WebGPU packs
(cd tools/web_test && blood build web_test.main -o ../../out/web_test)
out/web_test                # Both readbacks in Chrome, add --swiftshader for software rendering
```

---

## 3. Package & Spec Matrix

Always read the package's `README.md` and governing spec in `specs/` before editing or integrating a subsystem.

| Package Name | Path | Docs | Spec | Caps / FFI Needed by Consumer | Notes |
| --- | --- | --- | --- | --- | --- |
| `sgl.core` | `pkg/core` | [README](pkg/core/README.md) | [core.md](specs/core.md) | None | Pure Blood; deterministic across native & wasm32 |
| `sgl.anim` | `pkg/anim` | [README](pkg/anim/README.md) | [anim.md](specs/anim.md) | None | Pure Blood skeletal animation, IK, spring bones, SGMM motion matching, SGMT actions and `sgl.anim.biped` |
| `sgl.net` | `pkg/net` | [README](pkg/net/README.md) | [netcode.md](specs/netcode.md) | `caps: [.Net, .Random, .Clock, .Scheduler]` (varies by transport) | No FFI; memory, simulated, UDP, WebSocket |
| `sgl.physics` | `pkg/physics` | [README](pkg/physics/README.md) | [physics.md](specs/physics.md) | None | Pure Blood; depends on `sgl.core` & `math` |
| `sgl.input` | `pkg/input` | [README](pkg/input/README.md) | [input.md](specs/input.md) | `allow_ffi: true` (native) | macOS GameController/CoreHaptics, Linux `evdev`+`FF_RUMBLE`, Windows XInput + browser JS bridge |
| `sgl.audio` | `pkg/audio` | [README](pkg/audio/README.md) | [audio.md](specs/audio.md) | `allow_ffi: true` (native) | Headless/offline need no FFI; macOS AudioToolbox, Linux PulseAudio/PipeWire+ALSA, Windows WASAPI + Web Audio |
| `sgl.capture` | `pkg/capture` | [README](pkg/capture/README.md) | [capture.md](specs/capture.md) | `caps: [.Fs, .Process]` | Native FFmpeg (`libx264`) on `PATH`; types are Wasm-portable |
| `sgl.gpu` | `pkg/gpu` | [README](pkg/gpu/README.md) | — | `allow_ffi: true` | `sgl.gpu.Driver` extern service; Direct Metal (`tools/metal`), Direct Vulkan 1.3 (`tools/vulkan`), Direct D3D12 (`tools/d3d12`) & browser WebGPU (`web.mjs`) backends |
| `sgl.gpu_mock` | `pkg/gpu_mock` | [README](pkg/gpu_mock/README.md) | — | `allow_ffi: true` (`test_deps` only) | Self-contained, dynamically sized headless recording mock for GPU tests |
| `sgl.host` | `pkg/host` | [README](pkg/host/README.md) | — | `allow_ffi: true` (app binaries only) | Pull-based macOS/Linux/Windows native window + headless GPU (`tools/metal` on macOS, `tools/vulkan` on Linux & Windows, `tools/d3d12` on Windows), MetalFX, capture & 4-slot timing host |
| `sgl.r2d` | `pkg/r2d` | [README](pkg/r2d/README.md) | [r2d.md](specs/r2d.md) | `allow_ffi: true`, `caps: []` | 2D canvas, sprites, Aseprite, text, lights, shadows, immediate-mode UI |
| `sgl.r3d` | `pkg/r3d` | [README](pkg/r3d/README.md) | [r3d.md](specs/r3d.md) | `allow_ffi: true`, `caps: []` | Retained 3D renderer and `sgl.r3d.low_level` toolkit. See [docs/r3d-pipeline.md](docs/r3d-pipeline.md) for Layers 2a–5c |
| `sgl.r3d.asset` | `pkg/r3d_asset` | [README](pkg/r3d_asset/README.md) | [r3d.md](specs/r3d.md) | None | CPU scene import, material and mesh data, images, mips, rigs and external URI readers |
| `sgl.r3d.fs` | `pkg/r3d_fs` | [README](pkg/r3d_fs/README.md) | [r3d.md](specs/r3d.md) | `caps: [.Fs]` | Bounded glTF and image file loading, no GPU or FFI |
| `sgl.r2d.fs` | `pkg/r2d_fs` | [README](pkg/r2d_fs/README.md) | [r2d.md](specs/r2d.md) | `caps: [.Fs]`, `allow_ffi: true` | Disk textures, sheets, fonts and PNG output via `sgl.r2d` |
| `sgl.velox` | `pkg/velox` | [README](pkg/velox/README.md) | [velox.md](specs/velox.md) | `allow_ffi: true` | Stylized forward renderer with custom Slang styles |
| `sgl.shaders` | `pkg/shaders` | [README](pkg/shaders/README.md) | [shaders.md](specs/shaders.md) | `allow_ffi: true`, `caps: []` | Verified Slang shading/math include library (`<sgl/...>`) and standalone multi-backend `Module` selector |
| `sgl.display` | `pkg/display` | [README](pkg/display/README.md) | [display.md](specs/display.md) | `allow_ffi: true`, `caps: []` | Standalone Layer-2 camera & display post-processing stack (exposure, motion blur, DoF, bloom, local exposure, tone map, SMAA, FSR 1) |
| `sgl.upscale` | `pkg/upscale` | [README](pkg/upscale/README.md) | [upscale.md](specs/upscale.md) | `allow_ffi: true`, `caps: []` | Temporal upscaling with FSR 3 and MetalFX |
| `sgl.ao` | `pkg/ao` | [README](pkg/ao/README.md) | [ao.md](specs/ao.md) | `allow_ffi: true`, `caps: []` | Screen-space ambient occlusion and temporal visibility |
| `sgl.sky` | `pkg/sky` | [README](pkg/sky/README.md) | [sky.md](specs/sky.md) | `allow_ffi: true`, `caps: []` | Atmospheric scattering, sky backgrounds and probe filtering |
| `sgl.shadows` | `pkg/shadows` | [README](pkg/shadows/README.md) | [shadows.md](specs/shadows.md) | `allow_ffi: true`, `caps: []` | Directional cascades and screen-space contact shadows |
| `sgl.vfx` | `pkg/vfx` | [README](pkg/vfx/README.md) | [vfx.md](specs/vfx.md) | `allow_ffi: true`, `caps: []` | GPU particles and ribbon trails with origin rebasing and reactive output |
| `sgl.post_fx` | `pkg/post_fx` | [README](pkg/post_fx/README.md) | [post_fx.md](specs/post_fx.md) | `allow_ffi: true` | Shared DiligentFX temporal middleware for SSR (`.Crystal` in `sgl.r3d`), TAA (`.Taa`) and blue noise |
| `sgl.fidelity` | `pkg/fidelity` | [README](pkg/fidelity/README.md) | [fidelity.md](specs/fidelity.md) | `allow_ffi: true` | Standalone AMD FSR 3.1.4 temporal upscaler |
| `gltf` | `pkg/gltf` | [README](pkg/gltf/README.md) | — | None | Pure Blood glTF 2.0 / GLB v2 reader |
| `ktx2` | `pkg/ktx2` | [README](pkg/ktx2/README.md) | — | None | Pure Blood KTX2 reader + bounded Zstd |
| `bcdec` | `pkg/bcdec` | [README](pkg/bcdec/README.md) | — | None | Pure Blood BC1–BC7 block decoder |
| `font` | `pkg/font` | [README](pkg/font/README.md) | — | None | Pure Blood TrueType outline parser & glyph rasterizer |
| `mikktspace` | `pkg/mikktspace` | [README](pkg/mikktspace/README.md) | — | None | Pure Blood MikkTSpace tangent generator |

`sgl.display` owns auto exposure, bloom, local exposure, tone mapping, SMAA,
FSR 1, depth of field and motion blur, and `sgl.r3d` delegates those stages to
it. `sgl.upscale` owns MetalFX and FSR 3 integration. `sgl.ao`, `sgl.sky` and
`sgl.shadows` own visibility, atmosphere and directional shadow passes.
Velvet SSR remains in `sgl.r3d`.

---

## 4. Core Conventions & Blood 0.0.30 Rules

Keep these invariants in mind when reading or modifying code in this workspace:

1. **Host owns the loop and GPU lifecycle.** Packages never open windows, create devices/queues, or submit command encoders behind the caller's back. The host owns `device`, `queue`, `encoder`, presentation, submission, error scopes, and buffer mapping.
2. **Linear resource ownership.** Renderers, scenes, views, GPU registries, audio outputs, capture writers, and network handles are linear owners. Release them explicitly (`Type.release(move owner)` or `errdefer Type.release(move owner)`), including on error paths, and release dependents before their underlying device/sources.
3. **Opaque `u64` GPU handles (`sgl.gpu.Driver`).** Handles cross a C FFI boundary natively (`uintptr_t`) or a `BigInt` handle table in Wasm (`pkg/gpu/web.mjs`). Never fabricate handles from data, mix devices, reuse released handles, or pass mismatched object types. `0` means absent/optional.
4. **Frame settlement protocol.** Temporal and retained renderers (`sgl.r3d`, `sgl.post_fx`) distinguish recording from submission. Call `finish_frame` / `settle(true)` only after GPU submission; call `discard_frame` / `settle(false)` when dropping an encoder or rolling back an attempt.
5. **Blood 0.0.30 language specifics.**
   - Traits have pure methods (no effectful trait methods), so native FFI wrappers expose concrete types carrying `needs { ... }`.
   - Closures must be passed inline at the call site where required by Blood's effect/closure rules.
   - Blood has no transparent type aliases (`math.*` types are used directly or via constructors in `sgl.core`).
   - `make_*` is treated as a constructor naming convention by Blood 0.0.30 (e.g., `Pose.convert_to_additive` is used instead of `make_additive`).
   - External services cannot be implemented in pure Blood; headless GPU tests link `pkg/gpu_mock` (`record.c`) via `test_deps`.
   - In `match`, `is`, `let`, and `catch` patterns, `{ CONST }` always binds a local; write `{ CONST: CONST }` to match a const or unit variant.
   - Repeat-fill constructors (`std.Vec.filled` and the other `std` fill helpers) require `T: std.Clone`.
   - Root `Grant` entries require `source: .Blood` or `source: .Git { url, path? }`. Root `Grant` `via` hops must own locked revisions; parents forwarding `allow_ffi: true` must hold `allow_ffi: true`.
   - `pub impl` is rejected. So is `priv impl` when the head names only public declarations; write a bare `impl`, or wrap a private target. Do not put `pub`/`priv` on `impl` methods or `layer` operations. Root-namespace test titles must not start with `~impl:`.
   - Native FFI manifests use `Ffi.links` with optional `target` selectors (`macos`, `linux`, `windows`, or omitted for all targets). Run `blood rewrite --pass ffi-links --apply` when migrating leftover OS sections.
   - `std.sys.Poller` is move-only (not `Clone` or `Shareable`). Move the owned handle; share wakeups with `Poller.waker` and `Waker.share`.
   - Do not rebind a lent local while an inline slot borrow derived from it is still live, including across sibling call arguments. Returning or storing a `view buf<T>` formed from a lent local is rejected (`view_escapes`). Bind the replacement to a fresh local, finish the borrow before reassigning, or `.clone()` when the value must outlive the rebind.
   - TLS and crypto are capabilities (`needs { tls.Tls }`, `crypto.Crypto`). Provide a `tls.Tls` layer once at `main`/`test`. Blood 0.0.30 ships `tls.Disabled` (plaintext), `tls.awslc` (`tls.awslc.Sys` / `tls.awslc.Live`, AWS-LC), and `tls.Unaudited`. Any real TLS use goes through AWS-LC. `crypto.awslc` Dep and Grant entries need `caps: [.Random]` (`crypto.awslc.Live` does not add `std.sys.Random` to `needs`). This workspace does not perform TLS.
6. **Shader compilation.** Author game shaders in Slang. Use [the R3D compiler](tools/shader_tool/game.blood), [custom trace compiler](tools/shader_tool/trace.blood) or [Velox style compiler](tools/shader_tool/velox.blood). Keep built-in Slang and generator changes in Git. [Shader archives](docs/getting-started.md#building-a-game) and compiler caches belong in ignored `out/`. Use `out/sgl-shaders pack` with `metal`, `web` or `spirv` and add `--examples` for demos. Mock tests require no pack. WebGPU consumes compressed WGSL. Metal specializes precompiled libraries and compiles custom R3D passes on demand. Vulkan and D3D12 specialize Slang at pipeline creation via `tools/slang/`. D3D12 then uses SPIRV-Cross and DXC. Keep ABI changes synced across `pkg/gpu/driver.h`, the three native backends, `pkg/gpu/web.mjs`, `pkg/gpu_mock/` and Blood callers.
7. **Licenses & provenance.** Do not move or remove per-package `LICENSE-*.txt` files or `PROVENANCE.md` files; `THIRD_PARTY_NOTICES.txt` and embedded shader/source comments reference them by path. Record copied code in `licenses/upstreams.json` and [regenerate source and distribution notices](docs/licensing.md#maintaining-the-repository) when changing ports or dependency pins.
8. **Zero steady-state per-frame allocations.** Render and other hot paths must allocate neither heap storage nor GPU resources once warmed. Preallocate or pool resources on their owners, clear and reuse scratch vectors, and grow capacity only when enlarging a pool, resizing or reconfiguring. Inside `sgl.r3d.low_level`, use the private `BytePacker`, `write_stage_words`, `fill_zero_u32` and `view_buffers_into` for reusable uploads and bindings.
9. **Metal & Slang/WGSL shader gotchas.**
   - **Apple Metal AGX fast-math reciprocal divergence:** Default Metal fast-math (`fdiv arcp afn`) can schedule a software-folded reciprocal (`1.0 / d`) on one expression and hardware SFU `frcp(d)` (1 ULP apart on non-power-of-two divisors such as `0.75`) on another within the same function. Never use bitwise `==` on divided floats (e.g. `(a == b) & (a == c)` to detect coplanar or grid-aligned geometry); compare with an explicit scale- and span-relative tolerance.
   - **R3D & Display shader sources.** Author built-ins and callback shells in `pkg/r3d/shaders/slang/`, display passes in `pkg/display/shaders/slang/`, and shared includes in `pkg/shaders/slang/sgl/`. The WebGPU packs (`r3d.shaders.gz`, `display.shaders.gz`, `ao.shaders.gz`, `sky.shaders.gz`, `shadows.shaders.gz`, `vfx.shaders.gz`, `fidelity.shaders.gz`, `post_fx.shaders.gz`) contain Slang-generated WGSL. Keep layout changes aligned with the Blood pipeline keys and the pack generator. Exercise WebGPU readbacks as well as native scenarios because Metal does not execute WGSL. Keep SMAA lookup data in `pkg/display/smaa_tables.blood`.

---

## 5. Known Platform Limits & Tracked Issues

- **Linux & Windows native gamepads (#4):** Implemented via Linux `evdev` + `FF_RUMBLE` (`pkg/input/linux.c`) and Windows XInput (`pkg/input/win32.c`).
- **Linux & Windows native audio output (#5):** Implemented via Linux PulseAudio/PipeWire with ALSA fallback (`pkg/audio/linux.c`) and Windows WASAPI (`pkg/audio/win32.c`).
- **External glTF directory traversal (symlink TOCTOU):** Blood `0.0.30` lacks descriptor-relative `openat` on `std.sys.Fs` (tracked upstream in `anomalyco/blood#6741`; `std.os.DirFd` / `open_dir_at_nofollow` exists behind `std.os.Libc`); tracked in [#6](https://github.com/stevepryde/sgl-blood/issues/6). Prefer `sgl.r3d.asset.load_slice`, a caller-controlled `load_with_reader`, or protected directories.
- **Non-Windows AArch64 Clang floor:** Blood 0.0.30 requires Apple Clang 17+ or upstream Clang 18+ on macOS arm64 and Linux arm64. Windows and non-AArch64 keep Clang 16+. GitHub `macos-metal` (`macos-15`, default Xcode 16.4 / Apple Clang 17) meets this. GitHub `linux-vulkan` is x86_64. Debian 12 arm64 needs `clang-19` and `lld-19`.
- **Hardware ray queries / BLAS+TLAS (#7)** depend on native adapter support. The [portable BVH](specs/r3d.md#platform-limits) covers rigid geometry outside the TLAS, including on WebGPU.

---

## 6. Where to Read Next

- Behavioral specs: [`specs/README.md`](specs/README.md)
- Documentation index: [`docs/README.md`](docs/README.md)
- Architecture & package graph: [`docs/architecture.md`](docs/architecture.md)
- `sgl.r3d` internal layers (2a–5c): [`docs/r3d-pipeline.md`](docs/r3d-pipeline.md)
- Building & running examples: [`docs/examples.md`](docs/examples.md)
- [Compile motion clips and run the Blood player](docs/examples.md#motion-playback)
