# `sgl.r3d` Pipeline & Layer Internals

Low-level reference for the internal architecture and standalone building blocks of [`sgl.r3d`](../pkg/r3d/README.md) (Layers 2a through 5c). Most games interact only with the top-level `Scene`, `Renderer`, `View`, `ViewFrame`, and `CaptureSession` APIs documented in [`pkg/r3d/README.md`](../pkg/r3d/README.md) and [`specs/r3d.md`](../specs/r3d.md).

## Choosing a namespace

Both namespaces ship in the `sgl.r3d` package. The examples below use short
names for types in the current namespace.

- **`sgl.r3d`** owns retained scenes, views, rendering and capture. Use it for
  frame inputs, settings, content descriptions, typed IDs, shader assets,
  pipeline keys, compile plans, statistics and readback.
- **`sgl.r3d.low_level`** provides the standalone registries, layouts, draw
  lists, view resources and render stages described below. **Use these to build
  a custom game-specific renderer** on top of `sgl.r3d.Scene` that pulls in only
  the stages your game needs (for example, PBR + shadows + AO + Voxel GI +
  SSR/WSR + water/fog + exposure + AA + tone mapping, while omitting DoF,
  motion blur, outlines, multi-sample accumulation, or multi-view graphs). Run
  `blood map 'sgl.r3d.low_level.*' --sig` to inspect the available operations.
  See [Custom Game Renderers](architecture.md#custom-game-renderers-recommended-strategy)
  for when to compose `sgl.r3d.low_level` vs. building a zero-`sgl.r3d` renderer
  directly on `sgl.gpu` + Layer-2 packages.

A retained scene owns its registries. Borrow `scene.layouts()`,
`scene.samplers()` and `scene.shaders()` for custom pipeline setup.
Use `scene.scene_group()` and `scene.ray_maps()` for the current GPU
bindings after preparation. Keep the scene alive while using these borrows
and handles. Stages that change the scene delegate to its frame operations
so the scene checks the active attempt before handing over mutable state.
For a custom render target, call `scene.mark_render_texture_drawn(id)?`
after recording a draw to it.

Uniform and storage layouts, shader composition, slot tables, upload
mirrors, byte packers and scratch buffers are private implementation
details. The layer descriptions explain how those internals work.

## Pipeline stages

- [Shading and GPU bindings](r3d-bindings.md)
- [Retained geometry and scene state](r3d-scene.md)
- [Scene rays](r3d-rays.md)
- [Views and draw lists](r3d-views.md)
- [Geometry and lighting](r3d-lighting.md)
- [Reflections, water and post-processing](r3d-effects.md)

The [standalone example](../examples/layer2_smoke/main.blood) records the
same lower-level passes without a scene. [`sgl.ao`](../pkg/ao/README.md)
consumes depth, normal and motion. [`sgl.sky`](../pkg/sky/README.md) owns
the shared scattering tables, environment slots, per-view aerial volumes
and cubemap filters. [`sgl.shadows`](../pkg/shadows/README.md) fits cascades,
manages depth arrays and traces screen-space contacts. R3D supplies caster
draws, local lights, and scene-specific backdrop bindings.

## Frame cost and invalidation

For each stage, specify what enables it, which inputs invalidate its retained state and what happens if the encoder is discarded. Apply those rules to every view. Keep resources scoped to their owner. A camera move changes visibility and view data. A world replacement invalidates scene handles even if the new scene reuses the same numeric IDs.

### Prepare for first use

- Build the pipeline plan with the target formats, feature flags, material variants and sample counts used for drawing. Include variants that first become visible away from spawn. Test the route with cold and warm caches. Warm enabled variants during loading on a disposable encoder. Discard planned work without advancing animation, simulation or view histories.
- Reserve CPU scratch and GPU capacity for the scene. Borrow draw lists, reuse upload buffers and write timestamp results into caller-owned storage. Stable frames should allocate no heap storage and create no GPU resources. Measure the first visible use separately from steady rendering.

### Limit invalidation

| Change | Renderer work |
| --- | --- |
| Moving actor or platform | Update instance transforms, visibility and affected direct shadows. Reserve structural GI changes for objects that alter light transport between spaces, such as a door sealing a room. |
| Material or effect animation | Update instance parameters or dirty ranges. Reuse meshes, textures and bindings while their layout and contents allow it. Keep scene-wide work out of per-object updates. |
| Water height or depth | Use `Scene.set_water_pose` on the retained field when the footprint is unchanged. Reset deliberately when the simulation must restart. Rebind or retire consumers before removing a field. |
| Local reflection change | Use `LiveProbeStage` to schedule the required faces and filtering. Budget work across submitted frames. Give a fresh capture complete reflections before readback. Keep independent histories for camera and mirror views. |

### Verify the submitted workload

Compare fixed-camera, turning and moving runs at matched resolution and quality. Include first visibility, a shadow redraw, a clipmap boundary, a scene swap and a cancelled frame followed by retry. Record pass times, upload bytes, resource creation, pipeline misses, submissions and CPU waits. A short GPU pass can still block the CPU in a full queue. Check frame-time outliers and inspect the rendered result for stale shadows, missing reflections or incorrect history. Use a real backend for timing and submission behavior.
