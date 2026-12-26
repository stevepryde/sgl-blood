# Building & Running Examples

All example builds are driven by [`scripts/build`](../scripts/build) and write their outputs into the git-ignored `out/` directory. Complete the relevant setup in **[Getting Started](getting-started.md)** before running these commands.

---

## Pure-Blood Native Metal Smoke App (`host_smoke`)

Builds a standalone Blood executable using [`sgl.host`](../pkg/host/README.md) and [`sgl.r3d`](../pkg/r3d/README.md) with no per-app Objective-C/C wrapper:

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood build host_smoke.main --release -o out/host_smoke
out/host_smoke            # Headless Metal 3D render + readback + GPU timing check
out/host_smoke --window   # Interactive pull-loop Metal window
```

---

## Velox Interactive Ocean Window (macOS)

Requires macOS 15 or later, Xcode Command Line Tools, and Rust/Cargo (see [Native GPU Builds](getting-started.md#3-native-gpu-builds-optional--for-native-examples--hosts)). Uses Direct Metal (`tools/metal`) by default; set `SGL_BACKEND=wgpu` to link [`tools/wgpu`](../tools/wgpu/README.md) instead.

```sh
scripts/build window
open out/Velox.app
```

**Controls:**
- **Drag** — look around
- **Space** — pause or resume
- **Esc** — quit

The [AppKit host](../examples/velox/window.m) opens a `sgl_host` Metal surface backed by `CAMetalLayer`. [Blood](../examples/velox/window.blood) drives the camera and renders the open ocean and sky with the Thalassa style.

---

## Velox Offscreen Readback Check (Native)

Builds a headless native binary that verifies GPU rendering and readback without opening a window:

```sh
scripts/build native
out/velox out/card.rgba out/sky.rgba
```

The offscreen example checks a red panel, a warmed frame, and the sky after moving the panel. Output file paths are optional; each output is tightly packed 256×192 RGBA8 with no row padding.

The native build links statically against Direct Metal (`tools/metal`) on macOS or Rust `wgpu 30` (`tools/wgpu`) with `SGL_BACKEND=wgpu` / non-macOS, so no external GPU shared library is needed at runtime.

---

## Thalassa Sanctum Tour (macOS)

The [Blood tour](../examples/velox/tour.blood) runs for 48 seconds and loops. Blood assembles the [island](../examples/velox/island.blood), places vegetation and lights, generates shoreline data, and animates the camera and particles. The AppKit host uploads textures, presents each frame through Metal, and uses the original score as the playback clock.

### First-Time Asset Setup

1. Install the native tools above plus Python 3 with NumPy and Pillow.
2. Place the 17 GLB models and `score.wav` from the [matching `sgl-tech` revision](../pkg/velox/PROVENANCE.md) in `.local/thalassa/`. Assets stay local to your checkout (`.local/` is git-ignored).

### Build & Launch

From the repository root:

```sh
blood run thalassa
```

The launcher rebuilds the code in release mode and reuses previously prepared assets in `out/Thalassa.app`. To refresh assets or build the app without launching it, pass the asset directory explicitly:

```sh
scripts/build thalassa .local/thalassa
```

**Controls:**
- **Drag** — look around
- **Space** — pause or resume
- **Left / Right** — seek 5 seconds
- **R** — reset view and clock
- **M** — toggle sound
- **Esc** — quit

### Offscreen GPU Benchmark

Once `out/Thalassa.app` has been built, you can benchmark six fixed camera views headlessly on an adapter that supports timestamp queries. The benchmark reads only the prepared scene data, opens no window, and plays no audio:

```sh
scripts/build benchmark
mkdir -p out/timings
out/benchmark out/Thalassa.app/Contents/Resources out/timings
```

At 1920×1080 and 1280×720, the benchmark warms each of six fixed views once and records 12 frames per view in `out/timings/bench.csv`:

- `encode_ms` — CPU frame preparation and command recording up to encoder finish.
- `gpu_ms` — GPU time from the first through the last render pass.
- `wall_ms` — total wall time including submission, GPU completion, and timestamp readback.

The six 1080p BGRA8 captures are written separately. Because shadows can stay cached between samples, these timings do not predict frame rate along the moving tour.

---

## Velox Browser Demo (WebAssembly + WebGPU)

Requires LLVM Clang with Wasm support (`BLOOD_CC`), LLD `wasm-ld` (`BLOOD_WASM_LD`), and Rust's `wasm32-unknown-unknown` target:

```sh
rustup target add wasm32-unknown-unknown
scripts/build web
python3 -m http.server 8080 --bind 127.0.0.1
```

Open `http://127.0.0.1:8080/examples/velox/` in a WebGPU-enabled browser.

- The first pair of canvases shows the red panel and then the sky after moving it out of view.
- The second pair uses the Thalassa shader with the panel included in and excluded from the ocean reflection.
- The harness also checks cached output, odd-sized resize and restoration, direct and indirect light, and shadow invalidation.
- The root element reports `data-result="pass"` or `data-result="fail"`.
