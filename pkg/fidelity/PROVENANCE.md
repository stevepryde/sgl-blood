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
| `sp-fidelity/shaders/wgsl` | FP32 Slang port of the core helpers, FSR1 RCAS, SPD and FSR3 upscaler passes compiled offline to MSL 3.1 and WGSL |
| `sp-fidelity-wgpu/src/{lib,storage}.rs` | Core storage declarations, split SPD dispatch, atomic buffer transfer and group caching |

The canonical sources in `shaders/slang/` retain the upstream Core format
widening, explicit bounds handling, buffer atomics and split SPD reduction.
`depth.slang` ports the Blood backend's depth clear and transfer helpers.
`scripts/compile-slang-fidelity.sh` emits both WGSL and Metal from these
sources, validates all WGSL permutations with Naga, and writes the embedded
Blood modules under `shaders/`. Only PrepareInputs and the two accumulation
passes vary with context flags. Low-resolution motion has already passed
through jitter cancellation before accumulation.

Blood uses explicit layouts in place of runtime shader reflection. It clears
the atomic depth buffer directly before reconstruction and exports the result
to the shared texture with a compute pass. WebGPU supplies zeroed allocations.
Reset uses a queue upload for the four frame-info columns and render attachment
clears for the accumulation view and SPD base level. Only parity is needed from
the SDK's queued-frame index. The no-wave permutation uses analytical Lanczos
reprojection, so the host LUT generator requires no persistent GPU texture.
