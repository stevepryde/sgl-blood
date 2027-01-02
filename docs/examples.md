# Building & Running Examples

Run the commands from the repository root after [setting up the toolchain](getting-started.md).
Outputs go into the git-ignored `out/` directory.

---

The [browser scene](../examples/r3d_web/package.blood) and
[feature lab](../examples/feature_lab/package.blood) declare `caps: []`.
The native smoke test constructs geometry in memory, and the
[glTF scenarios](../examples/gpu_scenarios/assets/assets_gltf.blood)
use `sgl.r3d.asset.load_slice_with_options`. Native examples that write
captures grant their own filesystem access. See [package setup](getting-started.md#capability-gated-packages)
to load assets from disk.

## Native 3D examples

Start with [host_smoke](../examples/host_smoke/main.blood) to render a scene, read back pixels
and report GPU timing when available. Then run the [full GPU suite](../examples/gpu_scenarios/README.md)
or append `--smoke` for a short selection from every renderer group. See the
[R3D guide](r3d-examples.md) for individual lighting, reflection, motion and shader examples.
Only unsupported FSR 3, MetalFX and hardware ray query cases can skip. A missing device, unexpected fallback,
rendering error or pixel mismatch fails the run.

### macOS and Linux

[`scripts/sgl-cc`](../scripts/sgl-cc) selects Metal 3 on macOS and Vulkan 1.3 on Linux.

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood build host_smoke.main --release -o out/host_smoke
out/host_smoke
SGL_SHADER_EXAMPLES=1 BLOOD_CC="$PWD/scripts/sgl-cc" blood build gpu_scenarios.main --release -o out/gpu_scenarios
out/gpu_scenarios
```

### Lighting, Dynamic GI & Feature Lab

```sh
# 5-route dynamic GI lighting regression suite (272 frames + CPU ray-integral oracles)
BLOOD_CC="$PWD/scripts/sgl-cc" blood build lighting.main --release -o out/lighting
out/lighting --output out/lighting-run
out/lighting --route door --timing

# Cornell-style dynamic diffuse GI room (optional --stripe, --timing, --counters)
BLOOD_CC="$PWD/scripts/sgl-cc" blood build dynamic_gi.main --release -o out/dynamic_gi
out/dynamic_gi --out out/dynamic_gi.png

# SGL3D Feature Lab (native interactive window or headless still)
BLOOD_CC="$PWD/scripts/sgl-cc" blood build feature_lab_native.main --release -o out/feature_lab
out/feature_lab --still overview --size 1600x900 --out out/feature_lab_overview.png
```

For Vulkan diagnostics, run `SGL_VK_VALIDATION=1 out/gpu_scenarios`. Device setup
requires `VK_LAYER_KHRONOS_validation` and `VK_EXT_debug_utils` when enabled.

### Windows x64

Use [PowerShell with MSVC](getting-started.md#3-native-gpu-builds) and leave
`BLOOD_CC` unset. Run all commands in the same session.

```powershell
.\tools\d3d12\build.ps1
blood build host_smoke.main --release -o out\host_smoke.exe
.\out\host_smoke.exe
blood build gpu_scenarios.main --release -o out\gpu_scenarios.exe
.\out\gpu_scenarios.exe
```

Before launching either executable, set `$env:SGL_D3D12_WARP = "1"` to force
software rendering or `$env:SGL_D3D12_VALIDATION = "1"` to enable validation.
You can combine them. Validation requires the Direct3D 12 debug layer
from the Windows Graphics Tools optional feature.

On any desktop, pass `--window` to `host_smoke` for an interactive window
or `--window-frames 5` to exit after five presented frames. The headless
run accepts `--hw` to request hardware ray tracing and MetalFX.
`host_smoke` compiles the scene's pipelines before starting GPU timing or
acquiring the first drawable. It discards the warmup encoder without submitting it.

---

## Motion playback

Use the [offline motion compiler](../scripts/motion_compiler/README.md) to prepare
the included Kaze clips, then run the [Blood player](../examples/motion_playback/main.blood)
with [`sgl.anim`](../pkg/anim/README.md). It needs no GPU, FFI or `BLOOD_CC` wrapper.
The player checks locomotion, flight on ticks 5–14 and the
Cast action's destination at tick 20.

```sh
mkdir -p out
(cd scripts/motion_compiler && blood build motion.main --release -o ../../out/sgl-motion)
out/sgl-motion compile scripts/motion_compiler/example_kaze_manifest.json
blood build motion_playback.main -o out/motion_playback
out/motion_playback
```

---

## Velox Interactive Ocean Window

Use the [native build tools](getting-started.md#3-native-gpu-builds) for your platform.
The shell build uses Metal on macOS, Vulkan on Linux and Direct3D 12 or Vulkan with MinGW on Windows.

```sh
scripts/build window
open out/Velox.app   # macOS
out/velox_window     # Linux or Windows
```

**Controls:**
- **Drag** — look around
- **Space** — pause or resume
- **Esc** — quit

The [native loop](../examples/velox_native/window.blood) uses `sgl.host` for events and presentation.
The [shared scene](../examples/velox/window.blood) renders the open ocean and sky with the Thalassa style.

---

## Velox Offscreen Readback Check (Native)

Builds a headless native binary that verifies GPU rendering and readback without opening a window:

```sh
scripts/build native
out/velox out/card.rgba out/sky.rgba
```

The offscreen example checks a red panel, a warmed frame, and the sky after moving the panel. Output file paths are optional; each output is tightly packed 256×192 RGBA8 with no row padding.

The [Blood program](../examples/velox_native/main.blood) uses [`scripts/sgl-cc`](../scripts/sgl-cc) to link Metal on macOS, Vulkan on Linux
and Direct3D 12 on Windows with MinGW. Install the [shader SDKs](getting-started.md#2-slang-shaders)
and put `slang-compiler.dll`, `dxcompiler.dll` and `dxil.dll` on `PATH` for Direct3D 12.
For Vulkan on Windows, use `SGL_BACKEND=vulkan scripts/build native`.

---

## Thalassa Sanctum Tour

The [Blood tour](../examples/velox/tour.blood) runs for 48 seconds and loops. Blood assembles the [island](../examples/velox/island.blood), places vegetation and lights, generates shoreline data, and animates the camera and particles. The [native tour](../examples/thalassa/main.blood) uses `sgl.host` for presentation and the frames consumed by `sgl.audio` as its playback clock.

### First-Time Asset Setup

1. Install the native tools above. The Blood converter uses the pinned image package.
2. Place the 17 GLB models and `score.wav` from the [matching `sgl-tech` revision](../pkg/velox/PROVENANCE.md) in `.local/thalassa/`. Assets stay local to your checkout (`.local/` is git-ignored).

### Build & Launch

Build from the repository root and run the command for your platform.

```sh
scripts/build thalassa
open out/Thalassa.app     # macOS
out/thalassa              # Linux or Windows
```

The build reuses the prepared models, textures and score. Run
`scripts/build thalassa .local/thalassa` to refresh them from source.
The executable accepts a prepared resource directory as its optional first argument.
You can also run the Blood entry point directly after preparing the assets.

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood run thalassa.main --release
```

For native Windows Blood, [set up Direct3D 12](getting-started.md#3-native-gpu-builds)
and run the following in PowerShell. Use a prepared directory for the tour and benchmark.

```powershell
blood build velox_native.main --release -o out/velox.exe
blood build velox_native.window.main --release -o out/velox_window.exe
blood build thalassa.main --release -o out/thalassa.exe
blood build velox_native.benchmark.main --release -o out/benchmark.exe
```

**Controls:**
- **Drag** — look around
- **Space** — pause or resume
- **Left / Right** — seek 5 seconds
- **R** — reset view and clock
- **M** — toggle sound
- **Esc** — quit

### Offscreen GPU Benchmark

Once `scripts/build thalassa` has prepared the tour, you can benchmark six fixed camera views headlessly on an adapter that supports timestamp queries. The benchmark reads only the prepared scene data, opens no window, and plays no audio:

```sh
scripts/build benchmark
mkdir -p out/timings
out/benchmark out/Thalassa.app/Contents/Resources out/timings  # macOS
out/benchmark out/thalassa-assets out/timings                  # Linux or Windows
```

At 1920×1080 and 1280×720, the benchmark warms each of six fixed views once and records 12 frames per view in `out/timings/bench.csv`:

- `encode_ms` — CPU frame preparation and command recording up to encoder finish.
- `gpu_ms` — GPU time from the first through the last render pass.
- `wall_ms` — total wall time including submission, GPU completion, and timestamp readback.

The six 1080p BGRA8 captures are written separately. Because shadows can stay cached between samples, these timings do not predict frame rate along the moving tour.

---

## Browser WebGPU

With [the Wasm toolchain and a shader archive or Slang](getting-started.md#4-browser-webassembly--webgpu-builds-optional),
build `out/r3d_web.wasm`, `out/velox.wasm`, `out/feature_lab.wasm` and their `out/*.shaders.gz` files together.

```sh
BLOOD_CC=clang BLOOD_WASM_LD=wasm-ld scripts/build web
```

The [Blood test runner](../tools/web_test/) serves retained 3D and Velox over loopback,
launches installed Google Chrome and waits for each GPU readback.

```sh
(cd tools/web_test && blood build web_test.main -o ../../out/web_test)
out/web_test                 # Chrome's default adapter
out/web_test --swiftshader   # Software rendering
```

To inspect the canvases yourself, serve the repository root on localhost
port 8080 using a static file server.

- [Retained 3D](http://127.0.0.1:8080/examples/r3d_web/) checks colour and reversed depth as a red diamond moves between sides of the image, then compares the restored view with the first frame.
- [Velox](http://127.0.0.1:8080/examples/velox/) checks the red panel, sky, ocean reflections, cached output, resize and restoration, direct and indirect light, and shadow invalidation.

Both readback pages report `data-result="pass"` or `data-result="fail"` on their root element.
Open [Feature Lab](http://127.0.0.1:8080/examples/feature_lab/web/) to explore the interactive courtyard.
