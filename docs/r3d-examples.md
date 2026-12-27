# Learning the retained renderer from running examples

Start with [host_smoke](../examples/host_smoke/main.blood) to open a
device, render a lit scene and read a frame back. Use the
[twenty image scenarios](../examples/gpu_scenarios/README.md) to
isolate a particular effect. They share one device and renderer and
give each case its own scene. No art assets or reference screenshots
are required.

## Choose a starting point

| What you want to try | Code to follow | What to look for |
| --- | --- | --- |
| Diffuse PBR lighting | [`sunlight`](../examples/gpu_scenarios/lighting.blood#L4) | Turning the light 60 degrees halves the diffuse response. |
| Edit a material | [`recolor`](../examples/gpu_scenarios/lighting.blood#L19) | Changing the retained material turns a red wall blue on the next frame. |
| Occlusion and depth | [`occlusion`](../examples/gpu_scenarios/geometry.blood#L54) | Depth resolves to two and six metres. Removing the front instance reveals the rear surface. |
| Directional shadows | [`cascades`](../examples/gpu_scenarios/lighting.blood#L38) | Both receivers darken with two cascades enabled. A patch beside the far shadow stays lit. |
| Point shadows | [`local_shadow`](../examples/gpu_scenarios/lighting.blood#L61) | A blocker darkens the centre without changing the outer sample. |
| Spotlights | [`spotlight`](../examples/gpu_scenarios/lighting.blood#L80) | Green light reaches the inner cone and falls away outside it. |
| Voxel GI | [`indirect`](../examples/gpu_scenarios/lighting.blood#L94) | A red emitter behind the camera illuminates a previously dark wall. |
| Crystal and Velvet screen reflections | [`screen`](../examples/gpu_scenarios/optics.blood#L10) | Each method places the reflected card below the visible card. Five warm-up frames let history converge. |
| World and planar reflections | [`rear_mirror`](../examples/gpu_scenarios/optics.blood#L29) | The green source is behind the camera. Only a path with access to the offscreen scene can see it. |
| Transmission through a waterline | [`water`](../examples/gpu_scenarios/optics.blood#L52) | Red and green fade by different amounts along the submerged ray. The blue channel has zero extinction. |
| Stylized water | [`water` with styles](../examples/gpu_scenarios/optics.blood#L71) | The same volume switches from cool cel shading to warm lava. Adjust the [preset controls](../pkg/r3d/water_style.blood) before setting the medium. |
| Ocean displacement | [`ocean`](../examples/gpu_scenarios/optics.blood#L93) | Wave phase changes depth. Disabling the ocean restores the plane at four metres. |
| Skinning and motion after cancellation | [`skin`](../examples/gpu_scenarios/geometry.blood#L70) | A joint with 75% weight moves two metres. The image shifts 24 pixels even if a different pose was recorded and discarded first. |
| Game Slang | [`custom`](../examples/gpu_scenarios/geometry.blood#L93) | Vertex varyings select opposite colour channels on the left and right. Supply parameter bytes in shader layout order. |
| TAA, FSR 3 and MetalFX | [`temporal`](../examples/gpu_scenarios/temporal.blood) | TAA resolves a slanted edge, then loses that history on reset. Each upscaler starts at lower resolution and puts the card in a different position. |

## Move one case into a game

1. Start with the [camera and targets](../examples/gpu_scenarios/rig.blood).
   Preserve `Scene`, `Renderer` and each camera's `View` across frames.
   Keep the external texture alive as long as its view is in use.
2. Set up geometry and materials once. Change the instance, light or
   setting the case varies. The test camera has a square 90-degree field
   of view. At four metres, a metre spans 16 of its 128 pixels.
3. Follow `Rig.draw` to record into a caller-owned encoder. Record any
   diagnostic copy before submission. Call `finish_frame` after submission
   or `discard_frame` after dropping the encoder. Presentation success
   and GPU health are separate from whether submission took place.
4. In a game, leave readback out of the ordinary frame loop. For a
   capture, read linear HDR from `.Composite`, UV velocity from
   `.Motion`, or post-processed colour from the external target.
   Use `decode_diagnostic_depth` with the lens that produced the depth.
   The [readback contract](../specs/r3d.md#capture-inspection-and-readback)
   describes row alignment and storage.

For a browser host, [plan pipelines](../examples/r3d_web/web.mjs) on a
disposable encoder. Await the bridge before recording real frames.
The example moves an object across the screen and back, then compares
the repeated image with the original. For skeletal clips and actions,
[compile a local rig and run the CPU player](../scripts/motion_compiler/README.md#compile-the-included-example)
before uploading its palette.

## Author a game shader

Write callbacks in Slang. Compile each file into a Blood factory with the
[pinned SDK](getting-started.md#2-slang-shaders) and Python 3. The factory
returns a `ShaderAsset` containing the native and browser code, parameter
layout and resource bindings. Keep the source and generated asset together.

From the SGL root, regenerate the [two-colour material](../examples/gpu_scenarios/color_shader.slang)
and [ocean gauge](../examples/gpu_scenarios/gauge.slang) with

```sh
python3 scripts/compile-r3d-shader.py examples/gpu_scenarios/color_shader.slang \
    --kind material --namespace gpu_scenarios --name color_shader \
    -o examples/gpu_scenarios/color_shader.blood
python3 scripts/compile-r3d-shader.py examples/gpu_scenarios/gauge.slang \
    --kind material --input ocean --namespace gpu_scenarios --name gauge \
    -o examples/gpu_scenarios/gauge.blood
```

For another game, set `--namespace` to its Blood namespace and write the
output into that package. Use `--slangc` to select a compiler outside
`.local/slang/bin`. Rebuild after changing the callbacks or renderer contract.

| `--kind` | Slang callbacks | Parameter struct | Scene use |
| --- | --- | --- | --- |
| `material` | `material_vertex`, `material_surface` | `ShaderParams` | `scene.add_shader(asset, inputs)` |
| `glow` | `glow_fragment` | `GlowParams` | `scene.add_glow_shader(asset, inputs)` |
| `sky` | `sky_layer` | `SkyLayerParams` | `scene.add_sky_layer(asset)` |
| `hdr` | `hdr_effect` | `EffectParams` | `scene.add_hdr_effect(asset, inputs)` |
| `emission` | `ray_emission` | `RayEmissionParams` | `scene.add_ray_emission_shader(asset, size)` |
| `displacement` | `material_vertex` | `ShaderParams` | `validate_displacement(gpu, asset)` for standalone validation |

For ray displacement in a scene, use a material with a positive displacement
bound and no external inputs. See [ray producers](r3d-pipeline.md) and
[custom scene-ray passes](r3d-trace.md) for compute stages.

Declare one `--input` per resource, in the order passed to the scene. Choose
`texture2d`, `texture2d-array`, `texture3d`, `buffer` or `ocean`. For slot
zero use `shader_input_0` in a fragment callback and `shader_vertex_0(ctx, ...)`
in a vertex callback. The latter reads the correct snapshot for motion.
Leave bindings and entry points to the compiler. Use bounded loops with
at most 256 iterations of work across nested loops and helper calls.

In the [material example](../examples/gpu_scenarios/geometry.blood#L93),
`scene.add_shader(color_shader(), [])?` replaces a source string. Pack the
tint into 16 bytes and pass it to `scene.set_shader_parameters`. For other
layouts, use the field offsets in `asset.layout`. Use 32-bit float or integer
fields and portable row-major matrices. The sky limit is 96 bytes, the HDR
limit is 256 bytes and the other blocks allow 4,096 bytes. The asset is
trusted build output. A scene checks the kind and device limits at registration.

For [Velox styles](../pkg/velox/README.md), use `scripts/embed-velox.py`.

## Change a built-in shader

Author the built-in stage in [Slang](../pkg/r3d/shaders/slang/).
If the resources change, update the matching Blood bindings and
[pass layouts](../scripts/r3d_passes.py). On a Metal host with the
Slang 2026.24.2 SDK at `.local/slang`, run these commands from the repository root.

```sh
scripts/compile-slang-r3d.sh
git diff --stat -- pkg/r3d/shaders/generated
blood test sgl.r3d
BLOOD_CC="$PWD/scripts/sgl-cc" blood build gpu_scenarios.main --release -o out/gpu_scenarios
SGL_PIPELINE_CACHE=off out/gpu_scenarios
```

The generator compiles Metal variants, produces WebGPU modules and
packs shared Slang fragments for native specialization. Commit the
[generated modules](../pkg/r3d/shaders/generated/) alongside their source.
A shared include can affect multiple pipelines. Regenerate from source
to resolve output conflicts.

WebGPU also uses [browser shader modules](../pkg/r3d/shading_modules.blood)
to compose custom callbacks. When changing a provider used there, exercise
its [browser pipeline](examples.md#browser-webgpu) as well as the native scene.
