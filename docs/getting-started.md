# Getting Started

This guide covers installing the required toolchains, running the workspace test suite, and consuming SGL packages from a Blood game.

---

## Prerequisites

### 1. Blood Compiler (Required)

The [Blood workspace](../workspace.blood) pins **Blood `0.0.30`**. Install the [matching compiler release](https://github.com/anomalyco/blood/releases/tag/v0.0.30) and ensure `blood` is on your `PATH`.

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
the exact downloads and checksums. GPU builds use the standalone Blood
[shader tool](#building-a-game) to prepare shader packs. Pure Blood packages and
mock tests use no pack, SDK or download. A browser build can use a prebuilt
WGSL archive without installing Slang.

### 3. Native GPU Builds

Choose the row for your [`sgl.host`](../pkg/host/README.md) executable.

| Platform | Default backend | Build and runtime requirements |
| --- | --- | --- |
| macOS 15+ | [Metal 3](../tools/metal/) | Xcode Command Line Tools and the Slang SDK. Apple Silicon also needs Apple Clang 17+ (Xcode 16.3+) or upstream Clang 18+. Generating libraries locally also needs the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain` on Xcode versions that package it separately). |
| Linux | [Vulkan 1.3](../tools/vulkan/) | `clang`, `clang++`, `ar`, Slang SDK, Vulkan headers, loader and driver. A window also requires X11. x86_64 keeps Clang 16+; arm64 needs Clang 18+ (`clang-19` and `lld-19` on Debian 12). |
| Windows x64 | [Direct3D 12](../tools/d3d12/) | Native Windows Blood, PowerShell 7.4+, Visual Studio C++ Build Tools, Windows 11 SDK, LLVM on `PATH`, Slang SDK and SPIRV-Cross sources |

On macOS and Linux, set `BLOOD_CC="$PWD/scripts/sgl-cc"` on the native build command.
The [shell wrapper](../scripts/sgl-cc) also supports MinGW on Windows with Direct3D 12
or `SGL_BACKEND=vulkan`.

For native Windows Blood, leave `BLOOD_CC` unset and run
[`tools/d3d12/build.ps1`](../tools/d3d12/build.ps1) in the same PowerShell session
as the build and launch. It configures the MSVC library path, Slang and the SDK's DXC tools.
Distribute the matching x64 `slang-compiler.dll`, `dxcompiler.dll` and `dxil.dll` with your executable.
See [native examples](examples.md#native-3d-examples) for commands and validation options.

The [Velox and Thalassa examples](examples.md#velox-interactive-ocean-window)
use the same native host. Run `scripts/build native`, `window`, `thalassa` or
`benchmark` from the checkout in a shell with Blood 0.0.30 on `PATH`.
The script looks in `.local/bin` last. Thalassa also requires the
[local models and score](examples.md#first-time-asset-setup).

### 4. Browser WebAssembly + WebGPU Builds (Optional)

For the examples, install Slang to generate the shaders once or set
`SGL_SHADER_PACK` to a matching `web --examples` ZIP.
Use LLVM Clang with WebAssembly support and LLD's `wasm-ld`.
Set `BLOOD_CC` and `BLOOD_WASM_LD` to those executables for `scripts/build web`.
On macOS use LLVM Clang with the Wasm target. For the automated
[WebGPU examples](examples.md#browser-webgpu), install Google Chrome.

### 5. Optional Tooling

- **FFmpeg (`libx264` + `ffprobe`)** on `PATH` for [`sgl.capture`](../pkg/capture/README.md) native video encoding and tests.
- [Offline motion compilation](examples.md#motion-playback) uses Blood. Only the optional capture downloader needs curl.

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

The [shader tool](r3d-examples.md#author-a-game-shader) tests use the pinned
Slang SDK. Their GPU interface test also needs Clang and Node.js.

```sh
(cd tools/shader_tool && BLOOD_NO_VERDICT_CACHE=1 blood test)
```

---

## Using SGL Packages in a Blood Game

Add the SGL packages you need to your Blood workspace and declare them in your game's `package.blood`. Each package README documents its exact imports and requirements.

The [standalone GPU example](../examples/layer2_smoke/main.blood) combines
sky, ambient occlusion, shadows, upscaling and tone mapping. On macOS or Linux run

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood build layer2_smoke.main --release -o out/layer2_smoke
out/layer2_smoke
```

### Building a game

For a Git dependency, pin each direct SGL package to the same revision
and select its subdirectory, for example `path: "pkg/r3d"`. Run
`blood pkg lock` after adding or changing a pin. If your game
imports `sgl.r3d` and `sgl.gpu` directly, Blood also needs these grants in
the root `workspace.blood` (or the root `package.blood` for a single package)
for the GPU dependencies below. Use the same Git URL as the direct dependency.

```blood
grants: [
    Grant { via: ["sgl.r3d", "sgl.display"], source: .Git { url: "https://github.com/stevepryde/sgl-blood.git", path: "pkg/display" }, allow_ffi: true }
    Grant { via: ["sgl.r3d", "sgl.post_fx"], source: .Git { url: "https://github.com/stevepryde/sgl-blood.git", path: "pkg/post_fx" }, allow_ffi: true }
    Grant { via: ["sgl.r3d", "sgl.upscale"], source: .Git { url: "https://github.com/stevepryde/sgl-blood.git", path: "pkg/upscale" }, allow_ffi: true }
    Grant { via: ["sgl.r3d", "sgl.upscale", "sgl.fidelity"], source: .Git { url: "https://github.com/stevepryde/sgl-blood.git", path: "pkg/fidelity" }, allow_ffi: true }
    Grant { via: ["sgl.r3d", "sgl.ao"], source: .Git { url: "https://github.com/stevepryde/sgl-blood.git", path: "pkg/ao" }, allow_ffi: true }
    Grant { via: ["sgl.r3d", "sgl.sky"], source: .Git { url: "https://github.com/stevepryde/sgl-blood.git", path: "pkg/sky" }, allow_ffi: true }
    Grant { via: ["sgl.r3d", "sgl.shadows"], source: .Git { url: "https://github.com/stevepryde/sgl-blood.git", path: "pkg/shadows" }, allow_ffi: true }
]
```

When upgrading, use `sgl.fidelity` in dependency names, grant paths and
qualified Blood symbols. The directory remains `pkg/fidelity` and the WebGPU
archive remains `fidelity.shaders.gz`.

Build with Blood from your game directory. Use the SGL checkout that supplies
the game's packages for the native host, shader sources and WebGPU bridge.
For a local workspace, include the checkout's `pkg/*` directories in your
workspace members. For Git packages, use a checkout matching the pin. The
build uses the files on disk, including local edits. It never exports another
revision from Git.

On macOS and Linux, set `SGL_BLOOD` to the checkout's absolute path and run

```sh
blood pkg fetch
BLOOD_CC="$SGL_BLOOD/scripts/sgl-cc" blood build my_game.main --release -o out/my_game
```

Only a link that requests `sgl_native` builds a GPU backend. The backend
embeds the shaders. On Windows, use the [MSVC setup](#3-native-gpu-builds)
and run these commands in the same PowerShell session. The optional
`-BinDir` stages the Slang and DXC DLLs alongside the executable.

```powershell
& "$env:SGL_BLOOD\tools\d3d12\build.ps1" -BinDir out
blood build my_game.main --release -o out\my_game.exe
```

For [WebGPU](#4-browser-webassembly--webgpu-builds-optional) on macOS or
Linux, use the WebAssembly linker adapter.

```sh
BLOOD_WASM_LD="$SGL_BLOOD/scripts/wasm-ld" blood build my_game \
  --target wasm32-unknown-unknown --emit cdylib -o out/game.wasm
```

The adapter stages `sgl-gpu.mjs` and compressed WGSL in the game's `out/`.
For `-o dist/game.wasm`, set `SGL_WEB_OUT=dist` to stage assets alongside it.
Blood gives the linker a temporary file, so the adapter cannot infer the
final directory. Set `WASM_LD` to select a linker outside `PATH`. Serve only
[the groups your game uses](../pkg/gpu/README.md#browser-shader-packs).
For releases, [include the appropriate notices](licensing.md).

### Shader cache and authoring

The first game build generates shaders under the game's `out/shaders/`.
The [Blood generator](../tools/shader_tool/) keys each pack by its target,
Slang sources, generator code and toolchain pin. Unrelated SGL changes
reuse the pack. On a miss, the compiler reuses intermediate results for
unchanged inputs. Set `SGL_SHADER_CACHE` to an absolute path to share a cache.
Slang and Metal each use up to 10 parallel compiler jobs. Set
`BLOOD_THREADS` to a smaller number to leave more CPU time for other work.

For custom shaders or to prepare a pack separately, build the tool in the
SGL checkout and run it from that checkout.

```sh
(cd tools/shader_tool && blood build shaders.main --release -o ../../out/sgl-shaders)
out/sgl-shaders pack web
```

Choose `metal` for Apple Metal libraries, `web` for WGSL or `spirv` for
Slang fragments that Vulkan and Direct3D 12 specialize at runtime.
Add `--examples` for the demo shaders. SGL's example builds select these
automatically. To reuse an archive on another machine, set `SGL_SHADER_PACK`
to the printed ZIP's absolute path. The tool rejects incompatible inputs.
A matching web archive needs no Slang installation.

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

Packages that talk to native/browser GPU or OS drivers (`sgl.gpu`, `sgl.r2d`, `sgl.r3d`, `sgl.velox`, `sgl.display`, `sgl.post_fx`, `sgl.upscale`, `sgl.fidelity`, `sgl.ao`, `sgl.sky`, `sgl.shadows`, `sgl.vfx`, native `sgl.audio`, native `sgl.input`) require `allow_ffi: true`:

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
