# SGL for Blood

A game imports the packages it needs and owns its window or canvas, frame
loop and submission. This workspace contains the [Velox renderer](pkg/velox/README.md)
and its [GPU interface](pkg/gpu/README.md). It does not require an SGL checkout.

| Directory | Responsibility |
| --- | --- |
| [pkg/velox](pkg/velox/) | Blood scene and frame API, visibility, resource management, pass encoding and embedded WGSL |
| [pkg/gpu](pkg/gpu/) | Blood GPU service with wgpu-native C and browser WebGPU adapters |
| [examples/velox](examples/velox/) | A Blood consumer with native and browser hosts, including GPU readback checks |
| [tools/wgsl](tools/wgsl/) | Rust/Naga library for validating custom WGSL only |
| [specs](specs/velox.md) | Renderer behavior and ownership contract |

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
