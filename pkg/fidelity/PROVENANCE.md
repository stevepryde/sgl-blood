# FidelityFX upscaler sources

This is an unofficial Blood port of the standalone FSR 3.1.4 upscaler from
[sp-fidelity 0.3.8](https://github.com/stevepryde/sp-fidelity/tree/1414329d679fe4abd2778735b74d0ca4d5e0b1cc).
That port derives from [AMD FidelityFX SDK 1.1.4](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/tree/c6efa6bf7f2027b3ec94f28578bb5965eabb9e55).
The upstream [license file](LICENSE-sp-fidelity.txt) preserves the AMD and
Steve Pryde MIT notices and the upstream crate's additional notices.
AMD does not maintain this port.

| Source under the upstream crates | Blood adaptation |
| --- | --- |
| `sp-fidelity/src/fsr3upscaler/{mod,component,private,resources}.rs` | Public descriptions, history, resource allocation, constants and dispatch |
| `sp-fidelity/src/gpu/{core_cpu,fsr1,spd}.rs` | Half packing, RCAS and SPD setup |
| `sp-fidelity/src/blob_accessors/fsr3upscaler_shaderblobs.rs` | Active FP32 binding tables and permutation selection |
| `sp-fidelity/shaders/wgsl` | Three core modules, FSR1, SPD and all 25 upscaler modules in Blood raw strings, with trailing whitespace removed |
| `sp-fidelity/src/shaders.rs` | Directive evaluation and marked loop expansion, adapted using this workspace's MIT post_fx parser |
| `sp-fidelity-wgpu/src/{lib,storage}.rs` | Core storage declarations, split SPD dispatch, atomic buffer transfer and group caching |

The shader tests use BLAKE3 digests of the Rust assembler's complete output
for the SGL HDR, inverted depth, low resolution motion permutation. Use
`ffx_get_upscaler_wgsl_source` with Core formats, strict bounds, buffer atomics,
no wave operations, FP32 and no Lanczos lookup. Select sharpening for
AccumulateSharpen, both tile and tail variants for luma and tiles for the
shading-change pyramid. Apply the Core storage widening from `storage.rs`
and strip trailing whitespace on each line, retaining LF terminators.

Blood uses explicit layouts in place of runtime shader reflection. It clears
the atomic depth buffer directly before reconstruction and exports the result
to the shared texture with a compute pass. WebGPU supplies zeroed allocations.
Reset uses a queue upload for the four frame-info columns and render attachment
clears for the accumulation view and SPD base level. Only parity is needed from
the SDK's queued-frame index. The no-wave permutation uses analytical Lanczos
reprojection, so the host LUT generator requires no persistent GPU texture.
