# SGL for Blood

A game imports the packages it needs and owns its window or canvas, frame
loop and submission. This workspace contains [deterministic simulation utilities](pkg/core/README.md),
[2D and 3D physics](pkg/physics/README.md),
the [2D canvas](pkg/r2d/README.md), the [retained 3D renderer](pkg/r3d/README.md)
([sgl.r3d contract](specs/r3d.md)), the [Velox renderer](pkg/velox/README.md),
[screen-space reflections and temporal antialiasing](pkg/post_fx/README.md),
[FSR 3.1.4 upscaling](pkg/fidelity/README.md)
and their [GPU interface](pkg/gpu/README.md). It does not require an SGL checkout.

| Directory | Responsibility |
| --- | --- |
| [pkg/core](pkg/core/) | Fixed steps, hashing, seeded randomness, grids, animation, prediction and replay |
| [pkg/net](pkg/net/README.md) | Memory, UDP, binary WebSocket and server multiplexing |
| [pkg/physics](pkg/physics/) | Collision queries, character movement, 3D surfaces and planar vehicle impacts |
| [pkg/input](pkg/input/README.md) | Controller discovery, input events, held state and rumble |
| [pkg/font](pkg/font/README.md) | TrueType outlines, Unicode lookup, kerning and antialiased glyph masks |
| [pkg/mikktspace](pkg/mikktspace/README.md) | Per-corner MikkTSpace tangents for indexed triangles |
| [pkg/gltf](pkg/gltf/README.md) | glTF 2.0 and GLB v2 parsing, scene data and typed accessor reads |
| [pkg/ktx2](pkg/ktx2/README.md) | KTX2 texture metadata, mip levels and bounded Zstandard decoding |
| [pkg/bcdec](pkg/bcdec/README.md) | BC1–BC7 texture block decoding and cropped image output |
| [pkg/audio](pkg/audio/README.md) | Spatial playback, offline stereo rendering, macOS output and Web Audio |
| [pkg/capture](pkg/capture/) | Offline RGBA8 capture to H.264 MP4 with optional WAV audio |
| [pkg/r2d](pkg/r2d/README.md) | 2D assets, sprites, text, UI, lights, shadows and GPU rendering |
| [pkg/r3d](pkg/r3d/README.md) | `sgl.r3d` retained scenes, animation, multi-view rendering, reflections, capture and readback |
| [pkg/velox](pkg/velox/) | Blood scene and frame API, visibility, resource management, pass encoding and embedded WGSL |
| [pkg/post_fx](pkg/post_fx/README.md) | Shared frame context, blue noise, screen-space reflections and temporal antialiasing |
| [pkg/fidelity](pkg/fidelity/README.md) | Standalone AMD FidelityFX FSR 3.1.4 upscaling on Core WebGPU |
| [pkg/gpu](pkg/gpu/) | Blood GPU service with wgpu-native C and browser WebGPU adapters |
| [examples/velox](examples/velox/) | A Blood consumer with native and browser hosts, including GPU readback checks |
| [examples/thalassa](examples/thalassa/) | Blood launcher for the native macOS tour |
| [tools/wgsl](tools/wgsl/) | Rust/Naga library for validating custom WGSL only |
| [specs/core.md](specs/core.md) | Determinism and SGLR replay contract |
| [specs/netcode.md](specs/netcode.md) | Network delivery, wire formats and backpressure |
| [specs/physics.md](specs/physics.md) | Physics behavior, limits and deterministic state encoding |
| [specs/input.md](specs/input.md) | Gamepad mapping, connection lifetime and haptics |
| [specs/audio.md](specs/audio.md) | Clip lifetime, spatial mixing and playback behavior |
| [specs/capture.md](specs/capture.md) | Frame layout, audio muxing and encoder lifetime |
| [specs/r2d.md](specs/r2d.md) | Canvas rendering, texture updates, lighting and capture |
| [specs/r3d.md](specs/r3d.md) | Retained 3D frame lifecycle, view ordering, probes and output formats |
| [specs/post_fx.md](specs/post_fx.md) | Camera layout, frame continuity, reflection and history inputs |
| [specs/fidelity.md](specs/fidelity.md) | Upscaler inputs, temporal history, shared views and recording |
| [specs/velox.md](specs/velox.md) | Renderer behavior and ownership contract |

## Run from a checkout

The [Blood workspace](workspace.blood) pins Blood 0.0.22. Install the
[matching compiler](https://github.com/anomalyco/blood/releases/tag/v0.0.22)
on PATH. Use a current Rust toolchain with Cargo for the shader validator.
The renderer and scene code build with Blood. The example scripts put all
products in the ignored `out/` directory.

```sh
blood check
blood lint
blood test
```

### Native

Use a 64-bit host with Clang and a WebGPU-capable adapter. Extract the matching
[wgpu-native v29.0.1.1 release](https://github.com/gfx-rs/wgpu-native/releases/tag/v29.0.1.1)
under `.local/wgpu` or set `WGPU_NATIVE` to the directory containing `include/webgpu`
and `lib`. For example, on Apple Silicon with GitHub CLI and Xcode command line tools,

```sh
mkdir -p .local/wgpu
gh release download v29.0.1.1 -R gfx-rs/wgpu-native -p wgpu-macos-aarch64-release.zip -D .local
unzip .local/wgpu-macos-aarch64-release.zip -d .local/wgpu
```

On macOS 14 or later, launch the interactive ocean example with

```sh
scripts/build window
open out/Velox.app
```

Drag to look around, press Space to pause or resume, and press Esc to quit.
The [AppKit host](examples/velox/window.m) requests wgpu-native’s Metal backend
and presents directly to a CAMetalLayer. [Blood](examples/velox/window.blood)
drives the camera and renders the open ocean and sky with the Thalassa style.

For the offscreen example, run

```sh
scripts/build native
out/velox out/card.rgba out/sky.rgba
```

The offscreen example checks a red panel, a warmed frame and the sky after
moving the panel. Output paths are optional. The files are 256×192 RGBA8
with no padding. The native script targets Unix-like systems and has been
exercised on macOS arm64. Keep the wgpu-native shared library available.

### Thalassa Sanctum on macOS

The [Blood tour](examples/velox/tour.blood) runs for 48 seconds and loops.
Blood assembles the [island](examples/velox/island.blood), places vegetation
and lights, generates shoreline data and animates the camera and particles.
The AppKit host uploads textures, presents each frame through Metal and
uses the original score as the playback clock.

From the repository root, build and open the native Metal app with

```sh
blood run thalassa
```

For the first build, install the native tools above and Python 3 with NumPy
and Pillow. Put the 17 GLBs and `score.wav` from the
[matching sgl-tech revision](pkg/velox/PROVENANCE.md) in
`.local/thalassa/`. The assets stay local to your checkout.

The launcher rebuilds the code in release mode and reuses the prepared
assets in `out/Thalassa.app`. To refresh the assets or build the app
without launching it, pass the asset directory explicitly.

```sh
scripts/build thalassa .local/thalassa
```

Drag to look around. Space pauses or resumes, Left and Right seek five
seconds, R resets the view and clock, M toggles sound and Esc quits.

#### Offscreen benchmark

Once the app is built, use an adapter with timestamp queries. The benchmark
reads only the prepared scene data. It opens no window and plays no audio.

```sh
scripts/build benchmark
mkdir -p out/timings
out/benchmark out/Thalassa.app/Contents/Resources out/timings
```

At 1920×1080 and 1280×720 the benchmark warms each of six fixed views once
and records 12 frames per view in `bench.csv`. `encode_ms` covers CPU frame
preparation and command recording up to encoder finish. `gpu_ms` measures
the first through last render pass. `wall_ms` includes submission, GPU
completion and timestamp readback. The six 1080p BGRA8 captures are written
separately. Shadows can stay cached between samples, so these measurements
do not predict frame rate along the moving tour.

### Browser

Use Clang with Wasm support and wasm-ld. On macOS, point `BLOOD_CC` and
`BLOOD_WASM_LD` to your LLVM Clang and LLD wasm-ld executables. Apple Clang
alone lacks this target.

```sh
rustup target add wasm32-unknown-unknown
scripts/build web
python3 -m http.server 8080 --bind 127.0.0.1
```

Open [the example](http://127.0.0.1:8080/examples/velox/) in a WebGPU browser.
The first pair shows the card and then the sky. The second pair uses the
Thalassa shader with the same card included in and excluded from the ocean
reflection. The example also checks cached output, an odd-sized resize and
restoration, direct and indirect light, and shadow invalidation. The root element reports `data-result="pass"` or `"fail"`.

See [licensing](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.txt).
