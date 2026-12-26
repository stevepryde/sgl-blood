# Getting Started

This guide covers installing the required toolchains, running the workspace test suite, and consuming SGL packages from a Blood game.

---

## Prerequisites

### 1. Blood Compiler (Required)

The [Blood workspace](../workspace.blood) pins **Blood `0.0.22`**. Install the [matching compiler release](https://github.com/anomalyco/blood/releases/tag/v0.0.22) and ensure `blood` is on your `PATH`.

```sh
blood --version
```

### 2. Rust & Cargo (Required for Custom WGSL Validation & Examples)

Install a current Rust toolchain with Cargo to build the [`tools/wgsl`](../tools/wgsl/README.md) Naga shader validator. Pure Blood packages and tests run without Cargo, while native/browser rendering examples link `libsgl_wgsl.a` or `sgl_wgsl.wasm`.

### 3. Native GPU Builds (Optional — for Native Examples & Hosts)

Use a 64-bit host with Clang and a WebGPU-capable GPU adapter. Extract the matching [wgpu-native v29.0.1.1 release](https://github.com/gfx-rs/wgpu-native/releases/tag/v29.0.1.1) under `.local/wgpu` or point `WGPU_NATIVE` to the directory containing `include/webgpu` and `lib`.

For example, on Apple Silicon with GitHub CLI and Xcode Command Line Tools:

```sh
mkdir -p .local/wgpu
gh release download v29.0.1.1 -R gfx-rs/wgpu-native -p wgpu-macos-aarch64-release.zip -D .local
unzip .local/wgpu-macos-aarch64-release.zip -d .local/wgpu
```

### 4. Browser WebAssembly + WebGPU Builds (Optional)

Use Clang with WebAssembly support and `wasm-ld`, plus Rust's `wasm32-unknown-unknown` target:

```sh
rustup target add wasm32-unknown-unknown
```

On macOS, set `BLOOD_CC` and `BLOOD_WASM_LD` to your LLVM Clang and LLD `wasm-ld` executables — Apple Clang alone does not include the `wasm32` target.

### 5. Optional Tooling

- **FFmpeg (`libx264` + `ffprobe`)** on `PATH` for [`sgl.capture`](../pkg/capture/README.md) native video encoding and tests.
- **Python 3 with NumPy and Pillow** for preparing assets for the [Thalassa Sanctum tour](examples.md#thalassa-sanctum-tour-macos).

---

## Checking, Linting, and Testing

Run all commands from the repository root. Build artifacts from example scripts go into the git-ignored `out/` directory.

```sh
blood check
blood lint
blood test
```

To target a single package:

```sh
blood lint sgl.r3d
blood test sgl.core
```

If you need to bypass Blood's test verdict cache (for example when debugging non-cached runs):

```sh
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
Dep { name: "sgl.r3d", allow_ffi: true }
```

For GPU packages, your host application provides `sgl.gpu.Driver`. On macOS, the simplest path is [`sgl.host`](../pkg/host/README.md), which lets a pure-Blood `pub fn main()` open a headless GPU or pull-based Metal window and build directly with `BLOOD_CC="$SGL_BLOOD/scripts/sgl-cc" blood build` (no Objective-C, `--emit staticlib`, or `sgl.audio`/`sgl.input` framework workarounds). See [`examples/host_smoke/`](../examples/host_smoke/) for a complete pure-Blood example, or [`pkg/gpu/README.md`](../pkg/gpu/README.md) and [`examples/velox/`](../examples/velox/) for custom C/ObjC and browser WebGPU host wiring.

---

## Next Steps

- Run the interactive and offscreen demos: **[Building & Examples](examples.md)**
- Understand package boundaries and GPU ownership: **[Architecture](architecture.md)**
- Read a subsystem's behavioral contract: **[Specifications](../specs/README.md)**
