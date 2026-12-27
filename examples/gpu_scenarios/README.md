# Headless GPU scenarios

Run from the repository root with the [native build prerequisites](../../pkg/host/README.md).
On macOS and Linux use the native Metal or Vulkan backend.

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood build gpu_scenarios.main --release -o out/gpu_scenarios
SGL_PIPELINE_CACHE=off out/gpu_scenarios
```

Set `SGL_BACKEND=wgpu` on the build command to exercise the fallback backend.
For Windows D3D12 run these commands in the same PowerShell session.

```powershell
.\tools\d3d12\build.ps1
blood build gpu_scenarios.main --release -o out\gpu_scenarios.exe
.\out\gpu_scenarios.exe
```

Each scene renders simple planes at 128 × 128. The suite reads back
linear HDR, depth, motion or the final sRGB image.

- Diffuse lighting, material edits, occlusion, a spot cone, near and far
  cascade shadows, a point shadow and voxel GI from an offscreen emitter.
- Crystal and Velvet screen reflections, world rays and a planar mirror.
- Waterline transmission, cel-shaded and lava presets, and ocean displacement.
- Weighted skinning, motion after a canceled pose and custom WGSL.
- TAA accumulation and reset, FSR 3 and MetalFX upscaling.

Only unavailable adapter features for FSR or MetalFX produce a skip.
Missing devices, unexpected AA fallback, rendering or readback errors and
failed pixel comparisons return a nonzero exit status.
