# `tools/wgpu` (`sgl_wgpu`) — Native `wgpu 30.0.1` Backend for SGL for Blood

`sgl-wgpu` is a native-only Rust `staticlib` (`libsgl_wgpu.a`) wrapping **`wgpu 30.0.1`** directly behind the `sgl.gpu.Driver` (`sgl_*`) and `sgl.host.Native` (`sgl_host_*`) C FFI ABIs, and re-exporting `sgl-wgsl` (`sgl_validate`, `sgl_r3d_validate`) in a single archive so Blood executables link cleanly with zero duplicate Rust runtime symbols.

## Selecting the backend

For [`sgl.host`](../../pkg/host/README.md), the [shell wrapper](../../scripts/sgl-cc)
defaults to [Metal](../metal/) on macOS, [Vulkan](../vulkan/) on Linux and
[Direct3D 12](../d3d12/) on Windows with MinGW. Select `wgpu` at build time
without changing the Blood code. For example, on macOS or Linux run

```sh
SGL_BACKEND=wgpu BLOOD_CC="$PWD/scripts/sgl-cc" blood build host_smoke.main --release -o out/host_smoke
out/host_smoke
```

This backend builds its own copy of `sgl-wgsl` with Cargo.
The [Windows MSVC setup](../d3d12/build.ps1) always builds Direct3D 12.
The separate [Velox offscreen build](../../docs/examples.md#velox-offscreen-readback-check-native)
uses `wgpu` outside macOS or when selected with `SGL_BACKEND=wgpu` on macOS.

## Hardware features enabled when supported by the adapter

- **Hardware Ray Tracing:** `EXPERIMENTAL_RAY_QUERY`, BLAS (including compaction & deformed rebuilds), TLAS, and `BindingType::AccelerationStructure` (Metal macOS 15+ Apple Silicon, Vulkan, DX12 Tier 1.1).
- **Bindless Ray Maps:** `TEXTURE_BINDING_ARRAY`, `PARTIALLY_BOUND_BINDING_ARRAY`, and `SAMPLED_TEXTURE_AND_STORAGE_BUFFER_ARRAY_NON_UNIFORM_INDEXING` (up to 4,096 texture descriptors).
- **Hardware features:** `SHADER_F16`, `SUBGROUP`, `SUBGROUP_BARRIER`, `DEPTH_CLIP_CONTROL`, `TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES`, `RG11B10UFLOAT_RENDERABLE`, `FLOAT32_FILTERABLE`, `FLOAT32_BLENDABLE`, `DUAL_SOURCE_BLENDING`, `CLIP_DISTANCES`, `MULTI_DRAW_INDIRECT_COUNT`, `IMMEDIATES`, `PIPELINE_CACHE`, `SHADER_BARYCENTRICS`, `TIMESTAMP_QUERY`, `TIMESTAMP_QUERY_INSIDE_ENCODERS`, `TIMESTAMP_QUERY_INSIDE_PASSES`, `TEXTURE_COMPRESSION_{BC,ETC2,ASTC}`, Xcode GPU frame capture (`start/stop_graphics_debugger_capture`), and optional macOS **MetalFX** temporal upscaling (`MTLFXTemporalScaler`).

## Verification

```sh
export CARGO_TARGET_DIR="$PWD/out/cargo"
cargo test --manifest-path tools/wgpu/Cargo.toml
cargo build --manifest-path tools/wgpu/Cargo.toml --release
```
