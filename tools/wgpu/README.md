# `tools/wgpu` (`sgl_wgpu`) — Native `wgpu 30.0.1` Backend for SGL for Blood

`sgl-wgpu` is a native-only Rust `staticlib` (`libsgl_wgpu.a`) wrapping **`wgpu 30.0.1`** directly behind the `sgl.gpu.Driver` (`sgl_*`) and `sgl.host.Native` (`sgl_host_*`) C FFI ABIs, and re-exporting `sgl-wgsl` (`sgl_validate`, `sgl_r3d_validate`) in a single archive so Blood executables link cleanly with zero duplicate Rust runtime symbols and zero external `.local/wgpu` download.

## Why `sgl-wgpu` instead of `wgpu-native` (and switch-back note)

> **Switch-back note:** `wgpu-native` v29.0.1.1 does not expose `wgpu`'s BLAS/TLAS/acceleration-structure C APIs, `ExperimentalFeatures::enabled()` for Metal/Vulkan/DX12 ray queries, or `wgpu 30.x` Metal improvements (subgroups, pipeline cache, MetalFX HAL interop).
>
> **If/when `wgpu-native` ships full C API support** for:
> 1. `EXPERIMENTAL_RAY_QUERY` + `ExperimentalFeatures::enabled()`,
> 2. BLAS creation/compaction, TLAS creation/update, `build_acceleration_structures`, and `BindingType::AccelerationStructure`,
> 3. Bindless `TEXTURE_BINDING_ARRAY` + `PARTIALLY_BOUND_BINDING_ARRAY` + non-uniform indexing,
> 4. `SUBGROUP`, `MULTI_DRAW_INDIRECT_COUNT`, `IMMEDIATES`, and `PIPELINE_CACHE`,
>
> we can switch `pkg/host` and `scripts/sgl-cc` back to `pkg/gpu/native.c` + `wgpu-native` with zero changes to Blood packages (`sgl.gpu`, `sgl.r3d`, `sgl.r2d`, `sgl.host`, or game code), because everything sits behind the opaque `sgl_*` / `sgl_host_*` C ABI.

## Hardware features enabled when supported by the adapter

- **Hardware Ray Tracing:** `EXPERIMENTAL_RAY_QUERY`, BLAS (including compaction & deformed rebuilds), TLAS, and `BindingType::AccelerationStructure` (Metal macOS 15+ Apple Silicon, Vulkan, DX12 Tier 1.1).
- **Bindless Ray Maps:** `TEXTURE_BINDING_ARRAY`, `PARTIALLY_BOUND_BINDING_ARRAY`, and `SAMPLED_TEXTURE_AND_STORAGE_BUFFER_ARRAY_NON_UNIFORM_INDEXING` (up to 4,096 texture descriptors).
- **Apple Silicon / Metal hardware features:** `SHADER_F16`, `SUBGROUP`, `SUBGROUP_BARRIER`, `DEPTH_CLIP_CONTROL`, `TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES`, `RG11B10UFLOAT_RENDERABLE`, `FLOAT32_FILTERABLE`, `FLOAT32_BLENDABLE`, `DUAL_SOURCE_BLENDING`, `CLIP_DISTANCES`, `MULTI_DRAW_INDIRECT_COUNT`, `IMMEDIATES`, `PIPELINE_CACHE`, `SHADER_BARYCENTRICS`, `TIMESTAMP_QUERY`, `TIMESTAMP_QUERY_INSIDE_ENCODERS`, `TIMESTAMP_QUERY_INSIDE_PASSES`, `TEXTURE_COMPRESSION_{BC,ETC2,ASTC}`, Xcode GPU frame capture (`start/stop_graphics_debugger_capture`), and optional macOS **MetalFX** temporal upscaling (`MTLFXTemporalScaler`).

## Verification

```sh
export CARGO_TARGET_DIR="$PWD/out/cargo"
cargo test --manifest-path tools/wgpu/Cargo.toml
cargo build --manifest-path tools/wgpu/Cargo.toml --release
```
