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
| Ocean displacement | [`ocean`](../examples/gpu_scenarios/optics.blood#L104) | Wave phase changes depth. Disabling the ocean restores the plane at four metres. |
| Skinning and motion after cancellation | [`skin`](../examples/gpu_scenarios/geometry.blood#L70) | A joint with 75% weight moves two metres. The image shifts 24 pixels even if a different pose was recorded and discarded first. |
| Game WGSL | [`custom`](../examples/gpu_scenarios/geometry.blood#L107) | Vertex varyings select opposite colour channels on the left and right. Supply parameter bytes in shader layout order. |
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

## Change a built-in shader

Author the built-in stage in [Slang](../pkg/r3d/shaders/slang/).
If the resources change, update the matching Blood bindings and
[embedding layouts](../scripts/embed-r3d.py). On a Metal host with the
Slang 2026.24.2 SDK at `.local/slang`, run these commands from the repository root.

```sh
scripts/compile-slang-r3d.sh
git diff --stat -- pkg/r3d/shaders/generated
blood test sgl.r3d
BLOOD_CC="$PWD/scripts/sgl-cc" blood build gpu_scenarios.main --release -o out/gpu_scenarios
SGL_PIPELINE_CACHE=off out/gpu_scenarios
```

The generator checks WGSL with Naga and compiles the Metal variants.
Commit the resulting [generated modules](../pkg/r3d/shaders/generated/)
alongside their source. A changed shared include can affect multiple
pipelines. Regenerate from the source to resolve output conflicts.

The [public composition API](../pkg/r3d/shading_compose.blood) also
serves editable WGSL fragments for callers that replace modules. For
a stage exposed through that API, keep its [dependencies](../pkg/r3d/shading_modules.blood),
uniform offsets and shader behaviour aligned. The built-in renderer
selects its own precompiled variants. A passing image test exercises
that route, so validate the composed module separately when it changes.
