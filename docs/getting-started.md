# Getting Started

This guide covers installing the required toolchains, running the workspace test suite, and consuming SGL packages from a Blood game.

---

## Prerequisites

### 1. Blood Compiler (Required)

The [Blood workspace](../workspace.blood) pins **Blood `0.0.26`**. Install the [matching compiler release](https://github.com/anomalyco/blood/releases/tag/v0.0.26) and ensure `blood` is on your `PATH`.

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

For the examples, install Slang to generate the shaders once or set
`SGL_SHADER_PACK` to a matching `web --examples` ZIP.
Use LLVM Clang with WebAssembly support and LLD's `wasm-ld`.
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
and select its subdirectory, for example `path: "pkg/r3d"`. Run
`blood pkg lock` after adding or changing a pin. If your game
imports `sgl.r3d` and `sgl.gpu` directly, Blood also needs these grants in
the root `workspace.blood` (or the root `package.blood` for a single package)
for R3D's two GPU dependencies.

```blood
grants: [
    Grant { via: ["sgl.r3d", "sgl.post_fx"], allow_ffi: true }
    Grant { via: ["sgl.r3d", "fidelity"], allow_ffi: true }
]
```

Use one local SGL checkout with the [SDK installed](#2-slang-shaders).
The pinned commit must be in that checkout's Git history. The working branch
can stay where it is. From the game directory, run

```sh
alias sgl='/path/to/sgl-blood/scripts/sgl'
blood pkg fetch
sgl build my_game.main --release -o out/my_game
```

On Windows, use `python C:\path\to\sgl-blood\scripts\sgl build my_game.main --release -o out\my_game.exe`
in PowerShell with the [MSVC prerequisites](#3-native-gpu-builds). The launcher
copies the Slang and DXC runtime DLLs beside the executable.

For release builds, [generate and ship the notices for your target](licensing.md)
with the game.

The [launcher](../scripts/sgl) asks Blood for the locked `sgl.gpu` commit
and exports its build tools, host sources and shaders into the checkout's
`out/game-tools/<commit>/`. It uses the local SDK to build the selected backend.
Native executables link the shaders into the host. Games using the same shader
inputs share packs and intermediate compiler outputs in `out/shaders/`.
Both directories are disposable. No release or separate shader pin is needed.

For a [WebGPU build](#4-browser-webassembly--webgpu-builds-optional) on
macOS or Linux, run

```sh
sgl build my_game --target wasm32-unknown-unknown -o out/game.wasm
```

The launcher defaults to `--emit cdylib` for this target. It places the pinned
`sgl-gpu.mjs` bridge and compressed WGSL files beside the Wasm. Serve the
[shader files your game uses](../pkg/gpu/README.md#browser-shader-packs).
With a matching cached pack, the web build needs no Slang SDK.

To prepare a pack separately, run `python3 scripts/shaders.py web`, `metal`
or `spirv` in the matching SGL checkout. The [packer](../scripts/shaders.py)
prints a ZIP path. Set `SGL_SHADER_PACK` to that file to use it on another
machine. The packer rejects archives for different inputs. Metal generation
requires Apple's Metal compiler. The `spirv` pack contains shared Slang
fragments that Vulkan and Direct3D 12 specialize at pipeline creation.

Use `--examples` for the separate demo packs, which include Thalassa and,
on native targets, the GPU scenarios' material callbacks. Builds launched
from the SGL root select those automatically. Games use the library packs.

### Pure Blood Packages (No FFI or Host Capabilities)

Packages such as `sgl.core`, `sgl.anim`, `sgl.r3d.asset`, `sgl.physics`, `gltf`, `ktx2`, `bcdec`, `font`, and `mikktspace` need no FFI permission or capabilities:

```blood
Package {
    name: "my_game"
    caps: []
    deps: [
        Dep { name: "sgl.r3d.asset" }
        Dep { name: "sgl.core" }
        Dep { name: "sgl.anim" }
        Dep { name: "sgl.physics" }
    ]
}
```

### Capability-Gated Packages

Packages that use filesystem, networking, or process APIs declare capabilities in `package.blood` (for example `sgl.net`, `sgl.capture`, and file-loading helpers in `sgl.r2d.fs` and `sgl.r3d.fs`):

```blood
Dep { name: "sgl.capture", caps: [.Fs, .Process] }
```

For file paths, add `.Fs` to the application's `caps` and grant it to the
loader you use. A CPU tool can import scenes with `sgl.r3d.fs.load(path)?`
without linking a GPU backend. The 2D loader depends on the 2D renderer.

```blood
Dep { name: "sgl.r3d.fs", caps: [.Fs] }
Dep { name: "sgl.r2d.fs", caps: [.Fs], allow_ffi: true }
```

### GPU & Native FFI Packages

Packages that talk to native/browser GPU or OS drivers (`sgl.gpu`, `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.post_fx`, `fidelity`, native `sgl.audio`, native `sgl.input`) require `allow_ffi: true`:

```blood
Dep { name: "sgl.gpu", allow_ffi: true }
Dep { name: "sgl.r3d", allow_ffi: true }
Dep { name: "sgl.r3d.asset" }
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
