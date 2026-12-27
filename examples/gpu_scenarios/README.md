# Headless GPU scenarios

Run from the repository root with the [native build prerequisites](../../pkg/host/README.md).
The build includes the [example shader pack](../../docs/getting-started.md#shader-packs-for-pinned-games).
On macOS and Linux the native backend is Metal or Vulkan.

```sh
BLOOD_CC="$PWD/scripts/sgl-cc" blood build gpu_scenarios.main --release -o out/gpu_scenarios
out/gpu_scenarios
```

For Windows D3D12 run these commands in the same PowerShell session.

```powershell
.\tools\d3d12\build.ps1
blood build gpu_scenarios.main --release -o out\gpu_scenarios.exe
.\out\gpu_scenarios.exe
```

## Choosing a run

| Command | Coverage |
| --- | --- |
| `out/gpu_scenarios` | All cases available on the device. Use this for release testing. |
| `out/gpu_scenarios --smoke` | Short selection from every group for Linux Lavapipe and Windows WARP in CI. |
| `out/gpu_scenarios --list` | Case IDs and titles without opening a GPU. Combine with `--smoke` or `--filter`. |
| `out/gpu_scenarios --filter post_wetness` | Cases whose ID or title contains the given text, with case preserved. |

Use the same switches with `.\out\gpu_scenarios.exe` on Windows. To isolate
an entire group, filter on its prefix, for example `--filter canvas_`.
Case times include scene setup and GPU completion. Set `SGL_PIPELINE_CACHE=off`
to bypass SGL's on-disk pipeline cache. See [native validation](../../docs/examples.md#native-3d-examples)
for the Vulkan and D3D12 debug layers.

A skip means the adapter cannot run a case that explicitly requires FSR 3,
MetalFX or hardware ray queries. Check the skip list when testing a release.
Exit status 1 means a failure, including missing devices, unexpected AA
fallback, readback errors and pixel mismatches. Status 2 means invalid
arguments or no matches. The runner continues after an ordinary case failure
and stops if the host reports a GPU error.

## What the cases measure

The [runner](main.blood) shares one device and renderer. Each case starts
with a fresh scene and view. The [rig](rig.blood) can submit warmup frames
without readback and copy several attachments from the same frame before
submission. Tests compare measured pixels with geometric or lighting
predictions, or render a control with a known change. They need no external
art or reference screenshots.

| Cases | Examples of what can fail |
| --- | --- |
| [Assets](assets/), [scatter](scatter/), [particles](particles/) | Tangent orientation, projected outlines, atlas filtering and emitter lifetime |
| [Planar](planar/), [reflections](reflection/), [rays](rays/), [edges](edges/) | Mirror feedback, discarded history, displaced ray hits and narrow openings |
| [Lighting](gi/), [water](water/), [submerged](submerged/) | Light leaks, cached caster silhouettes, absorption and refraction |
| [Custom shaders](custom/), [post](post/), [accuracy](accuracy/), [temporal](temporal/) | Binding changes, HDR energy, subpixel coverage and ghosts after motion |
| [Capture](capture/), [canvas](canvas/), [Velox](velox/), [standalone effects](effects/) | Row pitch, sprite light masks, HUD ordering and temporal or reflection sampling |

See the [R3D examples](../../docs/r3d-examples.md) for smaller starting scenes.
Run the [Blood package tests](../../AGENTS.md#2-verification-commands) and
[browser readbacks](../../docs/examples.md#browser-webgpu) separately.
