# Getting Started

This guide covers installing the required toolchains, running the workspace test suite, and consuming SGL packages from a Blood game.

---

## Prerequisites

### 1. Blood Compiler (Required)

The [Blood workspace](../workspace.blood) pins **Blood `0.0.25`**. Install the [matching compiler release](https://github.com/anomalyco/blood/releases/tag/v0.0.25) and ensure `blood` is on your `PATH`.

```sh
blood --version
blood pkg fetch
```

### 2. Slang shaders

For native GPU builds or shader authoring, extract the platform archive
from [Slang 2026.24.2](https://github.com/shader-slang/slang/releases/tag/v2026.24.2)
into `.local/slang`. Keep its `bin`, `include` and library directories together.
The native build scripts accept an alternate SDK path in `SGL_SLANG_ROOT`.

For Direct3D 12, also extract the [SPIRV-Cross source archive](https://codeload.github.com/KhronosGroup/SPIRV-Cross/tar.gz/refs/tags/vulkan-sdk-1.4.357.0)
into `.local/spirv-cross` or `SGL_SPIRV_CROSS_ROOT`. Put `spirv_hlsl.hpp` and
the matching C++ sources directly in that directory. The backend builds
them into its library. Vulkan and Metal use Slang directly.

The [native workflow](../.github/workflows/native-backends.yml) includes
the exact downloads and checksums. GPU builds use Python 3.9+ to prepare
[shader packs](#shader-packs-for-pinned-games). Pure Blood packages and
mock tests use no pack, SDK or download. A browser build can use a prebuilt
WGSL archive without installing Slang.

### 3. Native GPU Builds

Choose the row for your [`sgl.host`](../pkg/host/README.md) executable.

| Platform | Default backend | Build and runtime requirements |
| --- | --- | --- |
| macOS 15+ | [Metal 3](../tools/metal/) | Xcode Command Line Tools and the Slang SDK. Generating libraries locally also needs the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain` on Xcode versions that package it separately). |
| Linux | [Vulkan 1.3](../tools/vulkan/) | `clang`, `clang++`, `ar`, Slang SDK, Vulkan headers, loader and driver. A window also requires X11. |
| Windows x64 | [Direct3D 12](../tools/d3d12/) | Native Windows Blood, PowerShell 7.4+, Visual Studio C++ Build Tools, Windows 11 SDK, LLVM on `PATH`, Slang SDK and SPIRV-Cross sources |

On macOS and Linux, set `BLOOD_CC="$PWD/scripts/sgl-cc"` on the native build command.
The [shell wrapper](../scripts/sgl-cc) also supports MinGW on Windows with Direct3D 12
or `SGL_BACKEND=vulkan`.

For native Windows Blood, leave `BLOOD_CC` unset and run
[`tools/d3d12/build.ps1`](../tools/d3d12/build.ps1) in the same PowerShell session
as the build and launch. It configures the MSVC library path, Slang and the SDK's DXC tools.
Distribute the matching x64 `slang-compiler.dll`, `dxcompiler.dll` and `dxil.dll` with your executable.
See [native examples](examples.md#native-3d-examples) for commands and validation options.

### 4. Browser WebAssembly + WebGPU Builds (Optional)

For the examples, set `SGL_SHADER_PACK` to the matching `web --examples` ZIP,
set `SGL_SHADER_RELEASE` to a tag with that archive, or install Slang to
generate it locally. Use LLVM Clang with WebAssembly support and LLD's `wasm-ld`.
Set `BLOOD_CC` and `BLOOD_WASM_LD` to those executables for `scripts/build web`.
On macOS use LLVM Clang with the Wasm target. For the automated
[WebGPU examples](examples.md#browser-webgpu), install Google Chrome and uv.

### 5. Optional Tooling

- **FFmpeg (`libx264` + `ffprobe`)** on `PATH` for [`sgl.capture`](../pkg/capture/README.md) native video encoding and tests.
- **Python 3 with NumPy and Pillow** for preparing assets for the [Thalassa Sanctum tour](examples.md#thalassa-sanctum-tour-macos).
- **Python 3.11+ with NumPy and SciPy** for [offline motion compilation](examples.md#motion-playback). The example uses uv to supply the packages.

---

## Checking, Linting, and Testing

Run all commands from the repository root. Build artifacts from example scripts go into the git-ignored `out/` directory.

```sh
blood check
blood lint
blood test sgl.core
```

The full suite includes `sgl.host`, which links a native backend. On macOS or Linux run

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood test
```

On Windows, run `blood test` after the PowerShell setup above.
To lint and test just the 3D renderer against the recording driver with the test verdict cache disabled, run

```sh
blood lint sgl.r3d
BLOOD_NO_VERDICT_CACHE=1 blood test sgl.r3d
```

To test the offline [game shader compiler](r3d-examples.md#author-a-game-shader)
with the pinned Slang SDK installed, run

```sh
python3 -m unittest discover -s scripts/tests
```

---

## Using SGL Packages in a Blood Game

Add the SGL packages you need to your Blood workspace and declare them in your game's `package.blood`. Each package README documents its exact imports and requirements.

### Shader packs for pinned games

For a Git dependency, pin each direct SGL package to the same revision
and select its subdirectory, for example `path: "pkg/r3d"`. If your game
imports `sgl.r3d` and `sgl.gpu` directly, Blood also needs these grants in
the root `workspace.blood` (or the root `package.blood` for a single package)
for R3D's two GPU dependencies.

```blood
grants: [
    Grant { via: ["sgl.r3d", "sgl.post_fx"], allow_ffi: true }
    Grant { via: ["sgl.r3d", "fidelity"], allow_ffi: true }
]
```

Use an SGL checkout at the revision in the game's `package.lock` for the
build tools and [browser bridge](../pkg/gpu/web.mjs). The native compiler
wrapper and Windows build script link the pack into the host. For a browser
game, run the following from the game directory, with `SGL_BLOOD` pointing
to that checkout. Set `SGL_SHADER_RELEASE` to a tag that carries the matching
archive when building without Slang.

```sh
python3 "$SGL_BLOOD/scripts/shaders.py" web --output out
```

Serve the [packs used by the game](../pkg/gpu/README.md#browser-shader-packs)
alongside the Wasm. The browser never runs Slang.

The [packer](../scripts/shaders.py) names each ZIP by backend and a digest
of its shader inputs, generator and compiler pin. Builds reuse matching ZIPs
in `out/shaders/` before starting a compiler. Revisions with unchanged inputs
can share an archive. Editing an include, a compiler flag or the generator
selects a fresh archive, including in source exports without Git metadata.

- For offline builds, set `SGL_SHADER_PACK` to a local ZIP, or pass
  `--archive PATH`. A pack for different inputs is rejected.
- For published assets, set `SGL_SHADER_RELEASE` to the engine's release tag
  or pass `--fetch TAG`. On a cache miss the packer requests the exact filename
  from that GitHub release. It never selects a floating latest release.
- With neither option, the packer builds the selected target on a cache
  miss. Local generation uses Slang for all three targets, including Velox
  style and pass layout checks. Metal also needs Apple's Metal compiler.
  The `spirv` archive shares Slang source fragments across Vulkan and D3D12,
  which specialize them with the Slang runtime at pipeline creation.

To produce an archive, run `python3 scripts/shaders.py web`, `metal` or `spirv`
from the matching SGL checkout. Each command prints the path to distribute.
Use `--examples` for the separate demo archives, which include Thalassa
and, on native targets, the GPU scenarios' material callbacks. Native builds
launched from the SGL root select those automatically. External games default
to the smaller library set. Set `SGL_SHADER_EXAMPLES=0` or `1` to override
that selection. Attach the required ZIPs to the matching release under their
original names, or give the files directly to the consuming build.

### Pure Blood Packages (No FFI or Host Capabilities)

Packages such as `sgl.core`, `sgl.physics`, `gltf`, `ktx2`, `bcdec`, `font`, and `mikktspace` need no FFI permission or capabilities:

```blood
Package {
    name: "my_game"
    deps: [
        Dep { name: "sgl.core" }
        Dep { name: "sgl.physics" }
    ]
}
```

### Capability-Gated Packages

Packages that use filesystem, networking, or process APIs declare capabilities in `package.blood` (for example `sgl.net`, `sgl.capture`, and file-loading helpers in `sgl.r2d`/`sgl.r3d`):

```blood
Dep { name: "sgl.capture", caps: [.Fs, .Process] }
```

### GPU & Native FFI Packages

Packages that talk to native/browser GPU or OS drivers (`sgl.gpu`, `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.post_fx`, `fidelity`, native `sgl.audio`, native `sgl.input`) require `allow_ffi: true`:

```blood
Dep { name: "sgl.gpu", allow_ffi: true }
Dep { name: "sgl.r3d", caps: [.Fs], allow_ffi: true }
```

The host provides `sgl.gpu.Driver`. For a native executable, add
`Dep { name: "sgl.host", allow_ffi: true }` to open a headless device or a window
from Blood's `pub fn main()`. See [host_smoke](../examples/host_smoke/) for a complete
app and [r3d_web](../examples/r3d_web/) for browser WebGPU integration.

---

## Next Steps

- Run the interactive and offscreen demos: **[Building & Examples](examples.md)**
- Understand package boundaries and GPU ownership: **[Architecture](architecture.md)**
- Read a subsystem's behavioral contract: **[Specifications](../specs/README.md)**
