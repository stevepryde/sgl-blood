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

### 2. WGSL Validation and Translation

Pure Blood packages and tests backed by `sgl.gpu_mock` need no Cargo.
The native GPU build scripts use Rust and Cargo to build [`tools/wgsl`](../tools/wgsl/README.md).
For Metal, Vulkan or Direct3D 12 you can instead set `SGL_WGSL_LIB` to the absolute path of a
[prebuilt archive](../tools/wgsl/README.md#direct-native-backends) matching your SGL revision, OS, CPU and ABI.
The Rust `wgpu` backend and browser builds still use Cargo.

### 3. Native GPU Builds

Choose the row for your [`sgl.host`](../pkg/host/README.md) executable.

| Platform | Default backend | Build and runtime requirements |
| --- | --- | --- |
| macOS 15+ | [Metal 3](../tools/metal/) | Xcode Command Line Tools and the Slang SDK in `.local/slang` or `$SGL_SLANG_ROOT` |
| Linux | [Vulkan 1.3](../tools/vulkan/) | `clang`, `clang++`, `ar`, Vulkan headers, loader and driver. A window also requires X11. |
| Windows x64 | [Direct3D 12](../tools/d3d12/) | Native Windows Blood, PowerShell 7.4+, Visual Studio C++ Build Tools, Windows 11 SDK, LLVM on `PATH` and the Rust `x86_64-pc-windows-msvc` target or matching WGSL library |

On macOS and Linux, set `BLOOD_CC="$PWD/scripts/sgl-cc"` on the native build command.
The [shell wrapper](../scripts/sgl-cc) also supports MinGW on Windows with Direct3D 12
or `SGL_BACKEND=vulkan`. Set `SGL_BACKEND=wgpu` with the wrapper to select
[Rust wgpu 30](../tools/wgpu/README.md).

For native Windows Blood, leave `BLOOD_CC` unset and run
[`tools/d3d12/build.ps1`](../tools/d3d12/build.ps1) in the same PowerShell session
as the build and launch. It configures the MSVC library path and the SDK's DXC tools.
Distribute the matching x64 `dxcompiler.dll` and `dxil.dll` with your executable.
See [native examples](examples.md#native-3d-examples) for commands and validation options.

### 4. Browser WebAssembly + WebGPU Builds (Optional)

Use LLVM Clang with WebAssembly support and LLD's `wasm-ld`, plus Rust's `wasm32-unknown-unknown` target.

```sh
rustup target add wasm32-unknown-unknown
```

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

To build or test the Rust WGSL validator:

```sh
export CARGO_TARGET_DIR="$PWD/out/cargo"
cargo test --manifest-path tools/wgsl/Cargo.toml --locked
```

---

## Using SGL Packages in a Blood Game

Add the SGL packages you need to your Blood workspace and declare them in your game's `package.blood`. Each package README documents its exact imports and requirements.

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
