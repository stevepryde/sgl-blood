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

## Contents

- [Layer 2a · Shared shading library](#layer-2a--shared-shading-library)
- [Layer 2b · GPU bindings and shader registration](#layer-2b--gpu-bindings-and-shader-registration)
- [Layer 3a · Retained scene registries](#layer-3a--retained-scene-registries)
- [Layer 3b · Scene and world content](#layer-3b--scene-and-world-content)
- [Layer 3c · Portable scene rays](#layer-3c--portable-scene-rays)
- [Layer 4a · Views and draw lists](#layer-4a--views-and-draw-lists)
- [Layer 4b · View resources and pipelines](#layer-4b--view-resources-and-pipelines)
- [Layer 5a · Geometry and lighting stages](#layer-5a--geometry-and-lighting-stages)
- [Layer 5b · Ray producers, reflections, water, ocean, fog and transparency](#layer-5b--ray-producers-reflections-water-ocean-fog-and-transparency)
- [Layer 5c · Camera effects, presentation and capture](#layer-5c--camera-effects-presentation-and-capture)

---

The [standalone example](../examples/layer2_smoke/main.blood) records the
same lower-level passes without a scene. [`sgl.ao`](../pkg/ao/README.md)
consumes depth, normal and motion. [`sgl.sky`](../pkg/sky/README.md) owns
the shared scattering tables, environment slots, per-view aerial volumes
and cubemap filters. [`sgl.shadows`](../pkg/shadows/README.md) fits cascades,
manages depth arrays and traces screen-space contacts. R3D supplies caster
draws, local lights, and scene-specific backdrop bindings.

## Layer 2a · Shared shading library

Author [built-in passes](r3d-examples.md#change-a-built-in-shader) in
[Slang](../pkg/r3d/shaders/slang/). Metal loads compiled libraries from the host pack and specializes function constants.
Vulkan and Direct3D 12 compile the selected entry with pipeline constants
on demand. Metal also uses Slang for custom R3D programs.

[The pack builder](../tools/shader_tool/) lowers the same Slang to WGSL for
WebGPU. The browser loads `r3d.shaders.gz`, `display.shaders.gz`, `ao.shaders.gz`,
`sky.shaders.gz`, `shadows.shaders.gz`, `fidelity.shaders.gz` and
`post_fx.shaders.gz` and supplies shader assets on
demand. Raster variants share code across layouts. WebGPU checks statically
used resources, so the pack selects the fallback code for absent bindings
before pipeline specialization.

The scene registers compiled game assets. Blood inserts the selected
callback between the pack's `_before` and `_after` fragments at pipeline
creation. The game supplies its parameter record. The renderer supplies
context types, helper functions and resource bindings. Custom trace stages
already contain a complete portable WebGPU module.

### Uploads

The public vertex records in `sgl.r3d.low_level` are `PackedVertex`,
`UvRect`, `InfluenceRecord`, `MorphDeltaRecord` and `GlowVertex`.
Use `record.pack_bytes()` for one record or `record.write_bytes(mut out)`
to append to an existing byte vector. Each type's `BYTE_SIZE` is the
serialized stride. The packers write little-endian words, explicit padding
and column-major matrices. Use `matrix_columns` for a `math.Mat4`.
Vertex buffers use their attribute offsets and strides, including the
76-byte glow vertex. Scene vertices use `PackedVertex.new` with a mesh UV
rectangle, a compressed quaternion frame and sRGB color in seven words.

[Layout tests](../pkg/r3d/shading_layout_tests.blood) exercise field offsets against
Naga and Rust layouts. [Mock tests](../pkg/r3d/slang_sources_tests.blood)
exercise pipeline selection, shader uploads and cache reuse without a pack.
[Browser readbacks](examples.md#browser-webgpu) exercise the generated WGSL.

---

## Layer 2b · GPU bindings and shader registration

Declare the package dependency with `allow_ffi: true`. Provide
`sgl.gpu.Driver` when creating resources or registering a shader asset.
`BindingTier.of(device)` selects Extended at 48 sampled textures per
stage. `BindLayouts.new(device)` owns the selected tier's frame, scene,
material, blended and caster layouts. Use `for_material(modifiers)` to
select the plain, wet or detail layout. Detail and wet detail share a
layout. `MAP_BINDINGS` preserves the 19-map order used by material records.

`Samplers.new(device)` creates the shared shadow, environment, linear,
trilinear and nearest samplers. Release both owners exactly once with
`Samplers.release(move samplers)` and `BindLayouts.release(move layouts)`.
Standalone layout constructors and `SamplerKey.new(sampler, anisotropy).create(device)`
return handles the caller releases separately.

Compile [game callbacks](r3d-examples.md#author-a-game-shader) offline.
Slang checks the signatures against the renderer's isolated contract.
The compiler derives resource access and the coat, volume, time, vertex-time
and sun flags from the callback call graph. A vertex resource also needs
a binding for the previous submitted frame.

```blood
let shader = scene.add_shader(color_shader(), [])?
let material = sgl.r3d.SurfaceMaterial.default()
material.shader = .Some(sgl.r3d.MaterialShader {shader, displacement_bound: 0.0})
```

The scene checks the shader kind, ordered input kinds, parameter size and
per-stage device limits. The registry retains the active backend's callback,
its resource metadata and its parameter layout. Use
`scene.replace_shader(shader, next_asset)?` to update existing materials.
Registration failures use the typed `ShaderError` cases.

The [GPU bridge](../pkg/gpu/driver.h) supports 3D uploads, explicit views,
per-axis sampling, ranged bindings, copies and indirect draws.
`VertexLayout.append_attributes` emits a slot for `pipeline_3d`. Render
and compute pipelines accept zero to four layouts. `begin_render_3d`
accepts up to eight colors, optional resolves, independent depth and
stencil operations, and timestamps. A depth-only pass has empty color
slices. Supply 0.0 for reverse-Z depth clear.

---

## Layer 3a · Retained scene registries

Use one set of registries per scene. Each ID includes a generation issued
by the Blood runtime. Removing a resource frees its index for reuse. A
stale ID or an ID from another registry cannot resolve to the replacement.
Registry operations report `SceneError`.

### Preparing geometry

`PreparedModel` needs no driver. Build it on a worker from a vector of
`ModelMesh` values with live material IDs, then transfer ownership to the
render thread. Create the model registry with the same upload context as
the materials so placement can check the device limits before allocating.

```blood
let models = sgl.r3d.low_level.Models.new(gpu,.Enabled)
let instances = sgl.r3d.low_level.Instances.new()
let prepared = PreparedModel.with_options(move meshes,PreparedModelOptions {outlines:true})?
let model = models.add(mut materials,move prepared)?
let instance = instances.add(mut models,materials,InstanceState.new(model),.Moving)?
```

`PreparedModel.new` uses default options. Enable `outlines` before
uploading meshes that may draw ink, including their LOD alternatives.
`with_shader_data` takes meshes, one vector per mesh and options. Each
vector is empty or contains one four-float row per vertex. The model and
registry must have the same `ray_data` setting. Preparation builds the triangle BVH for rigid models when enabled.
Use the scene methods for material and texture addresses in the ray source.

`Models.set_lods` takes up to eight alternatives from other rigid models.
The base mesh supplies their material. A live instance or LOD reference
pins a model, and models pin their materials. Deforming instances must
move. `Instances.set_deformation` accepts joint matrices and morph weights.
`WorldPlacement.world` supplies absolute f64 translation. Its pose supplies
the rotation and scale. Use `WorldPlacement.local` for a matrix already
relative to the render origin. `Instances.move_origin` takes a delta and
rebases both current and submitted poses.

### Uploads and frames

- Pass the device and queue as `UploadContext`. Create `sgl.r3d.low_level.MaterialSources.new(gpu)`
  to own the texture and shader registries. Add images in asset order and give `Materials.add`
  their IDs alongside the authored maps and `SurfaceMaterial` values.
  For KTX2 use `sgl.r3d.asset.Image.Compressed(sgl.r3d.asset.CompressedImage.from_ktx2(bytes)?)`.
  BC7 uses two views. ETC2 and ASTC colour sampling uses the decoded
  companion when the driver only exposes a linear compressed format.
- `MaterialSources` also owns `RenderTextures` and `Shaders`. Register
  buffers and textures with `ShaderResources` and pass the returned
  handles' `.id` values in shader input order. Material, glow, sky and HDR
  registration use the Layer 2b validators. Read parameter sizes and field
  offsets with `scene.shader_parameters_layout(id)?` or the corresponding
  glow, sky-layer or HDR-effect query.
- `Instances.prepare_frame(mut models,materials,gpu)` uploads dirty geometry,
  object and shader records, draw candidates, sets, chains and skinning
  dispatches. Scene source offsets are in u32 words. The separate shadow
  position and index ranges are in elements. Run the deform stage before
  drawing. After upload, borrow the current handles from `models.geometry`
  with `source_buffer()`, `ray_instances_buffer()`, `positions_buffer()`,
  `indices_buffer()` and `outlines_buffer()`. Growth can replace the buffers.
  Bind the current buffers with `Objects.bind` or pass
  `Objects.buffers` to `Shaders.bind` for custom inputs.
- Call `Materials.prepare_frame()` once per attempt and
  `Shaders.prepare_frame(id,mut resources)` for each drawn surface shader.
  After submission,
  call `Instances.finish_frame()`, `Materials.finish_frame(queue)`,
  `RenderTextures.finish_frame()` and `Shaders.finish` for submitted material
  shaders. On a discarded attempt skip those calls, release snapshots with
  `Materials.discard_frame(queue)` and `Shaders.discard_frame(mut resources)`,
  then prepare again.
- `RenderTextures.replace(id,gpu,desc,mut materials)` resizes a target
  and rebinds its live materials. A failed resize keeps the previous picture.
- `LookupTables.new(gpu)` uploads the LTC and DFG array. Use
  `Environments.new(gpu)` for the neutral fallback, panorama and filtered
  PMREM pairs, or cube faces awaiting filtering. `Selections.live` returns
  the surviving members in instance index order.

### Ownership

Keep each GPU owner unique. Create shared layouts and samplers before
materials. Release instances before models, models before materials, and
materials before their sources. Release HDR effects, sky layers and
material sources before shader resources. Release environments and lookup
tables independently. Finish with the shared layouts and samplers.
`release` takes a mutable registry and also works after a failed upload.

---

## Layer 3b · Scene and world content

`Scene.new(gpu, options)` creates a linear owner for the layouts, samplers,
lookup tables, registries and GPU allocations. The caller keeps the device
and queue. `SceneOptions.ray_data` defaults to `.Enabled` and must match
prepared models. See [Layer 3c](#layer-3c--portable-scene-rays) for ray preparation and compute work.

```blood
let scene = Scene.new(UploadContext {device,queue},SceneOptions {})?
errdefer Scene.release(move scene)
let ids = scene.add_asset(asset)?
let instance = scene.add_instance(InstanceState.new(ids.model),.Static)?
let light = scene.add_light(Light.default())?
let attempt = scene.begin_frame()
scene.prepare_view(camera,[width,height],encoder)?
// Encode and submit the renderer's passes here.
let committed = scene.finish_frame(attempt)
Scene.release(move scene)
```

### Frame history and ownership

- Change retained content with the scene's methods. `add_asset` creates the
  main and instanced models and materials. The scene retires their images
  when the final material releases them. Images registered with
  `add_texture` remain caller-managed through `remove_texture`.
- `set_render_origin([x,y,z])` takes an absolute f64 origin. It validates
  pending placements, bounds and effects before moving the scene. Prepare
  the open attempt again if the origin changed after preparation.
- `begin_frame` returns a unique attempt. `prepare_view` uploads the scene
  using the primary camera for sprite order and ocean sampling.
  `prepare_frame(encoder)` uses an identity view and a one-pixel viewport.
  Pass the drawing encoder to either method for GPU decal atlas transfers.
  Upload-only preparation may omit it. Pending transfers then wait for
  `encode_ray_updates(encoder)` or the next preparation with an encoder.
  `finish_frame(attempt)` commits only a prepared, matching attempt.
  `discard_frame(attempt)` drops staged history. Beginning another attempt
  discards any open one. Either close retires transient geometry and glow
  shader references. A failed preparation can be retried before closing.
  `RenderTextures.drawn(id)` sets `pending` even if the attempt is later
  discarded. A replacement also sets it. `changed(id)` stays true through
  the next successful finish and the following frame so a screen can
  conservatively reject stale history.
- `Scene.release(move scene)` consumes the scene, including pending work.
  Use the individual Layer 3a release methods only with standalone owners.

### World content

- `set_directional_lights` accepts up to two lights. `lights.primary_sun()`
  selects the first active one. `add_light`, `set_light` and `remove_light`
  update local illumination and GI edits. Static shadow casters use 16 m
  triangle clusters grouped into 64 m cells.
- `add_decal_image` supplies decals and spot cookies. The atlas holds
  separate colour and data placements with replicated borders. Remove
  referring decals and lights before removing an image.
- Preparation gathers visible mirror and screen receivers in `surfaces`.
  Each carries a model-space bound covering all LODs and displacement,
  a pose and a visibility group. `footprints` marks changed opaque meshes
  and their last submitted coverage. Use view-wide rejection on overflow.
  Discarding a frame preserves the previous submission.
- `set_light_grid` and `set_probe_grid` accept a grid and x-fastest
  irradiance and sky visibility cells. Pass an empty slice for an empty
  volume. `write_light_cells` updates a subvolume by ID and cell offset.
- `add_sprite_image` provides images shared by sprite batches and particle
  pools. `set_sprites` replaces a batch. `step_particle_pool` queues an
  interval and bursts until submission. A discarded attempt keeps that
  request for retry. Use `update_effects` for glow batches, `add_lines` and
  `add_triangles` for debug vertices, and the heat, fog and mist updates
  for the other frame effects.
- `set_baked_specular_probes` replaces the baked collection. Each cube
  uses seven prefiltered mip levels in level order, six faces per level.
  `add_live_specular_probe` registers a capture. Check `probe_needs_refresh`
  after static or GI changes. `publish_live_probe` takes filtered RGBA16F
  texels. Live and baked probes share a face size and encoding. BC6H
  requires device support and a baked-only collection.
- Assign an `add_planar_reflector` ID to `SurfaceMaterial.planar_reflector`.
  A blended receiver must be lit, transmitting and receive screen-space
  reflections. Materials hold the plane until edited or removed.
- `add_water_field` accepts a square `WaterBasin` and optional obstacle mask.
  `water_shore` returns no view without a mask. An all-open mask stores
  the field diagonal. Changing the mask restarts waves on a flat surface.
  `advance_water` queues the surface for upload. `sample_water` reads the
  last submitted surface. `set_water_medium` and `set_water_caustics`
  attach optics and the receiver. Pass `.None` to detach them.
  `add_ocean` supplies a periodic Phillips spectrum. `SceneOptions.ocean`
  selects zero, two, three or four bands and defaults to Low. Pass the
  ocean's `.id` as a shader input. Current and submitted samples use
  separate buffers.
- `add_scatter` holds a rigid model and its materials. Blended, outlined,
  planar and render-texture-emissive materials are ineligible.

---

## Layer 3c · Portable scene rays

The portable walker uses the same two buffers on native GPUs and
WebGPU. The source starts with the visibility mask and static and moving
roots. It holds level-zero texture data, material and section records,
indices and packed vertices. The second buffer holds inverse transforms,
model BVHs and both instance BVHs. The model builder uses 16-bin surface
area splits. Each four-way node has outward-rounded bounds and leaves
hold at most four triangles or instance indices. Instance rays preserve
world distance through nonuniform scale.

Set `SceneOptions.ray_data` and `PreparedModelOptions.ray_data` to
`.Disabled` together to omit ray images, ray records and BVHs. Raster
pulling still uses the shared geometry buffer.

Native hosts with compatible adapters can opt into [hardware ray queries](../pkg/r3d/README.md#hardware-ray-queries).
Rigid instances share a BLAS per model. Skinned, morphed and displaced
instances rebuild individual BLASes from their current positions. The
TLAS uses the stable object index as its custom index. Its mask distinguishes
static and moving objects and directional shadow casters. The candidate
query tests masked triangles in the shader. Baseline queries leave masked
rigid models on the portable walk.

- Set `set_ray_visibility_mask` before preparation. Group zero is always
  visible. Opaque and masked rigid meshes participate when capture is
  enabled. A blended mesh needs a ray alpha cutoff. Transmission and
  skinned or morphed instances stay outside the portable walk.
- For a rigid model with ray data and at least four triangles in total,
  call `PreparedModel.with_ray_displacement` before adding it.
  Supply `set_instance_ray_positions` with every model-space vertex in mesh
  order, or call `use_material_ray_displacement` to run each positive-bound
  material vertex shader without external inputs. At least one mesh must
  have such a shader. Other meshes keep their rest vertices in the same BVH.
  Call again after changing the set of displacement shaders. Pass `.None`
  to clear positions. `ray_displacement` reports the selection after
  preparation, including fallback to rest geometry on a storage limit.
- Register a procedural HDR image with `add_ray_emission_shader` and
  attach it to materials with `set_procedural_ray_emission`. Update its
  parameter block with `set_ray_emission_parameters`. External emission requires HDR, so
  `set_ray_emission` rejects the available RGBA8 shader textures.
  Shared images have one mip chain while in use. Pass `.None` to restore
  authored emission before removing a producer.

For GPU displacement or emission, use the caller's command encoder.
Set the clock and consumers before preparing the view. The default
consumers are GI and all reflections.

```blood
let attempt = scene.begin_frame()
scene.set_ray_time(seconds)?
scene.set_ray_consumers(gi,reflections)
scene.prepare_view(camera,size)?
scene.encode_ray_updates(encoder)?
// Record ray consumers and submit the encoder.
let submitted = scene.finish_frame(attempt)
```

Call `discard_frame(attempt)` for an abandoned encoder. A discarded
bake remains dirty for the next attempt. An origin change invalidates a
prepared view and the next prepare rebases both instance trees.

---

## Layer 4a · Views and draw lists

Keep one `ViewHistory` and one `FrameViews` per camera. After
`Scene.prepare_view`, resolve `EffectiveConfig.for_scene` and call
`FrameContext.prepare` with the render and output sizes, render origin,
jitter, teleport distance, light grid, voxel placement and spare cascades.
Use `VoxelPlacement.empty()` without GI and `Cascades.new()` for the
first frame. A nonpositive distance disables automatic
teleport resets. `camera_cut` always starts fresh. Use `ViewHistory.settle`
with the submission result, including `false` for abandoned attempts.

- `view_camera`, `view_history` and `view_effective` build stable, jittered,
  reflected, cube and shadow views and pack the frame lighting. The shader
  offsets clip coordinates by twice the jitter stored in the view uniform.
  Use the jitter returned by `AntialiasingStage.prepare` for temporal rendering.
  A reflected camera keeps its unclipped lens for depth, LOD and shadows.
- `view_culling` and `view_cascades` select visible mesh ranges and LODs
  and fit overlapping, texel-snapped directional shadows. Each split
  uses 10%, 20% or 50% of the range from the camera near plane to the
  shadow distance, in order. The final cascade ends at that distance.
  For mirrors the near bound advances to the shallowest intersection
  between the cropped rays and the oblique clip plane. Parallel and
  backward rays never reach the visible side, so a crop crossing the
  horizon uses the steepest forward ray. Mirrors with no intersection
  in shadow range draw no cascades. Half and quarter resolutions use
  at most two. The fit rounds the receiver span outward and leaves
  room for coarse snapping and filtering even on the first split.
- `view_clusters` supports camera tile candidates, one culled list,
  cubic world cells and logarithmic frustum slices. Slang passes read the
  grid kind directly on every backend. The grid precedes
  three-word headers and light then decal indices. The separate fog
  buffer uses two-word headers and dense retained then transient indices.
- `view_population`, `view_extras` and `view_draw_list` gather geometry,
  sprites, glow and departure marks. `FrameViews.prepare` builds the CPU
  batches, uploads their shared instances and prepares camera and cascade
  buffers. Create pass bindings after preparation, since growth may
  replace handles. Create a `Binder` with `Binder.new(pass)` and call
  `begin_pass(pass)` to reset cached bindings for each new pass.
- `view_draw_gpu` provides indirect command, dispatch, visible-instance,
  indexed caster and scatter buffers. Call `encode_reset` before the cull
  dispatches. Supply the compiled pipeline and groups through `DrawBinding`.
  Draw each cascade's `indexed` runs alongside its GPU list. Use
  `IndirectRuns` for CPU-selected indexed or scatter draws. For
  statistics, `encode_copy` records a staging copy and `finish` accepts
  the host-mapped bytes after submission. The driver has no mapping API.

Call `release` on `FrameViews` and separately owned lists, sky bindings and
readback buffers. The scene owns the material groups and placement buffers.

---

## Layer 4b · View resources and pipelines

Keep each resource owner on one device. Handles returned by a cache belong
to that cache. Record their use before replacing or releasing them.

- Resolve render, scene and output extents with `ViewSizes.resolve`, passing
  whether FSR or MetalFX is running. Call `ViewTargets.resize` with those sizes and
  `TargetOptions` before recording. Only changed attachments are replaced.
  An allocation failure leaves the previous set usable. Set `masks` when
  drawing temporal masks and `keep_masks` to hold them between uses.
  Set `shadow_mask` for traced shadows. Contact shadows use their own mask.
  After `prepare`, set `TargetOptions.transmission` from `FrameViews.transmission_target`.
  This keeps the scene mip chain resident for eligible glass on the extended
  binding tier even when the camera turns away. Visibility masks, mirror
  exclusions and the active water surface still limit eligibility.
  `FrameViews.transmission` controls the copy and mip passes for visible draws.
- Call `begin_depth` before writing opaque and receiver depth. Call
  `finish_depth` only for a finished frame. A retry preserves the previous
  depths. `CaptureTargets.resize` manages a six-face probe and a separate
  planar picture. A zero edge or zero planar extent releases that part.
  `CaptureRequest.prepare` applies the shutter and lens sample to a fresh
  copy of the frame input.
- After scene and view preparation, use `FrameBindings.for_view` with
  the current shadow, fog and GI resources. Supply neutral views for
  disabled stages. `ViewBindings` caches lit, unlit, water, shadow,
  caster and blended groups. `CachedGroup` pins the layout and each
  resource, including buffer ranges in its key.
- Build a `PipelineKey` with `for_draw`, then select the pass's target
  layout, shadow mode and feature switches. `GeometryPipelines.get`
  compiles misses. At frame commit the renderer drops stale shader revisions
  and keeps the current and preceding combinations of geometry features.
  Draws from every camera, mirror, shadow and probe across all submitted
  samples count together. Only a feature set absent from the current
  combination advances history. Skipping optional passes, planning and
  discarding attempts leave history intact. For a standalone cache, call
  `retain` to keep the two latest distinct specializations.
- Use `renderer.compile_step(scene,mut plan,budget)?` to warm the renderer's
  geometry cache or `plan.step` for a standalone cache. Each step spends
  its budget on misses and leaves a failed slot pending for retry. On commit,
  the renderer protects completed slots from plans stepped since the last
  commit separately from draw history. A new batch replaces that protection.
  When draw history next advances without a new batch, the protected features
  join the new combination and age with it.
- Each view shares one `PostFx` between Crystal SSR and TAA. The AA stage
  calls `PostFx.prepare` before rasterization and `prepare_taa` for TAA jitter.
  After marking planar coverage, call `PostFx.begin` once to upload both
  cameras. Supply the coverage view only for Crystal to pack receiver and
  opaque lobes. Resolve reflections before the final transparent pass and TAA
  after exposure. Settle both the AA stage and `PostFx` with the submission
  outcome. `MotionTiles.encode` writes tile and neighbourhood maxima into
  the open compute pass. Call `ComputeGroups.finish` before reusing the
  encoder.
- [`TracePaths`](r3d-trace.md) composes a compiled Slang stage with the portable or hybrid provider and caches
  ordinary and observed entries. For diagnostics, call `RayObservation.begin`
  once per frame, `prepare` before tracing and `reduce` after the trace pass.
  Use `copy_totals` to stage the counters and `RayWork.read` on the bytes
  mapped by the host.

Use `forget_inputs` to drop cached references when retiring view inputs.
Call each owner's `release` when done. Compile plans own no GPU resources.

---

## Layer 5a · Geometry and lighting stages

Create one set of stages per view. The caller owns the encoder, scene,
`FrameViews`, `ViewTargets`, `ViewBindings` and `GeometryPipelines`. Each
stage owns its compute pipelines, cached groups and intermediate targets.
Pass output views or buffers to the next operation through the frame
bindings. No stage calls another stage.

- Begin the scene frame and resolve `EffectiveConfig`. If using voxel GI,
  pass the placement from `DynamicGiStage.placement` to `FrameContext.prepare`.
  `PrepareStage.frame` sets ray time, visibility and consumers, prepares
  the scene, dispatches particle emission and simulation, and fills
  `FrameViews`. Use `PrepareStage.encode` alone for scene preparation
  without the view lists. Each path prepares the scene once.
- `DeformStage.encode` applies skin and morph work to the geometry pool.
  `MipChainsStage.encode` downsamples matching textures in groups of four
  or singly. Use `refresh` for procedural emission alone. The broader
  `Scene.encode_ray_updates` already includes that refresh.
- `CullStage.encode` writes indirect draws for instances, sections and
  scatter using the prepared frame context. Use `encode_casters` for each
  cascade before rendering it. For camera occlusion,
  draw early depth, call `build_depth` to reduce reverse-Z depth into
  Hi-Z, then cull and draw the late list. `LightCullingStage.encode`
  refines the camera cluster lists with tile depth or a sky fallback.
- Each camera and mirror owns a `DirectionalShadowsStage`. Its depth
  array grows on demand for one to four cascades at the selected
  resolution. Submitted samples reuse unjittered cascades. The renderer
  keeps a separate stage for probes at the largest capture resolution
  and layer count requested. It fits each split to the allocated size.
  All six faces share one stabilized projection per split. Cache keys
  distinguish static bakes from live captures. An interrupted capture
  invalidates partial depth. `encode` draws indirect and indexed casters.
  `contact` takes a projected
  light and a short, medium or long reach. For portable ray shadows,
  pass the shadowed sun index and eligible local light IDs in priority
  order to `assign`. Pass its table to `traced` for tracing, tile
  classification, temporal filtering and full-resolution upsampling.
- The renderer owns a `LocalShadowPool` for the current scene. Reachable
  cameras with matching visibility, time and map inputs share the
  largest requested atlas across their frustums and visible mirrors.
  Sun inputs must also match when a custom surface reads the sun.
  The first camera supplies the eye for distance-faded scatter. Empty
  groups bind a one-pixel depth array. Active groups cache static depth
  and copy changed tiles before adding moving casters.
  A live probe reads a matching camera slot when it meets the requested
  resolution and covers every light reaching the requested faces.
  Otherwise it records into a separate
  slot. Static bakes use a single depth texture per slot. Each writer
  has its own upload buffers because queue writes precede submission.
  Only committed recordings publish local cache keys. Planning or discarding
  another scene restores the previous pool and capture stage.
- `OpaqueStage.encode` records reverse-Z depth, G-buffer, lighting or
  fused MRT passes. Request `.Depth` for each culling phase and `.Fused`
  once for lighting. When the device attachment budget requires a split,
  these calls draw the G-buffer (with a separate anisotropy pass if needed)
  and lighting respectively. Lighting and fused passes draw the backdrop.
  `ambient_occlusion` returns the packed visibility and bent normal view
  after depth reduction, [XeGTAO](../pkg/r3d/LICENSE-xegtao.txt) and temporal
  denoising. `project_water` returns the receiving material when caustics
  are active. Use `lighting` to bind masks and the optional water volume.
- The renderer's `SceneSkyPool` allocates Bruneton tables on the first
  procedural sky. Cameras with the same atmosphere share transmittance and
  multiscattering. Each distinct sky uniform and custom layer input in one
  recording gets its own sky view, uniform buffers, diffuse axes and GGX
  atlas. Queue writes precede submission, so only the filter scratch and
  constant step buffers are shared across different skies. Environment
  maps project axes separately by map, filtered view and yaw.
- A new sky or camera cut records all 16 atlas steps. Later edits capture
  the sharp faces and advance one filter step per frame. A probe borrows
  the input camera's sky, finishing any outstanding filtering in place.
  Planning and discarded frames never advance the cycle. Switching scenes
  saves the submitted pool until the new scene commits.
- Mirrors use the parent camera's sky radius for the horizon and sun
  discs. Direct sunlight and shadow selection use the actual camera,
  reflected eye or probe centre.
  Each perspective camera with atmosphere enabled and a positive aerial
  strength uses a lazy `AerialSkyStage` for its own unjittered rays. A
  mirror uses its reflected view, cropped projection and signed eye height
  above the atmosphere's ground. The march clamps individual samples at
  ground level so a virtual eye below ground preserves the altitude of
  the air beyond the mirror. Probes have no aerial volume.
- `ProbePrefilterStage.encode` builds the source mip chain for a completed
  cube capture and filters seven roughness levels with GGX. `copy_to`
  takes the destination cube index and array capacity in cubes. It writes
  all six faces of each level to the array.
- `DynamicGiStage.encode` rebuilds newly exposed or edited clipmap bricks,
  culls sections, voxelizes triangles and resolves directional surfaces.
  It injects direct light and filters the radiance atlas, with propagation
  above Low quality. Use `atlas()` as the cone tracing input.

### Voxel clipmap & cone-tracing invariants

When modifying `Voxelize.slang` or `VoxelCones.slang`, preserve these geometric invariants:

- **8-cell brick snapping (`VOXEL_BRICK = 8`):** Cascade origins snap to `8 * cell`. The nearest snap is at most four cells from the eye per axis. Hysteresis and staggered updates may hold a previous origin only while the eye remains less than six cells from its centre on that axis. Never treat `0.5 * n * cell` from `eye` as the cascade bound (which clamps border texels and pops across brick snaps), and avoid unconditionally subtracting `4 * cell` from `0.5 * n` (which evicts `.Low` `n = 32` rays early). Bound cascade reach with the triangle-inequality radius `|p - eye| + |eye - center|` plus lifted sample clearance and `0.5 * pitch` trilinear support: it stays strictly inside `[0.5, side - 0.5]`, is $C^0$-continuous across brick snaps, and preserves full centered reach.
- **3D space-diagonal step suprema:** Euclidean stepping (`dist += s * step_pitch`) inside $L_\infty$ clipmap cubes takes up to $\sqrt{3}\times$ as many steps along 3D space diagonals as along axis-aligned chords when empty-brick skipping is blocked. Size cone loop caps from the 3D space-diagonal global supremum across the widest preset (e.g. `576` steps for `.High` `48³ × 4` at `s = 0.35`), not 1D or 2D chords.
- **1-cell signed sheets, concave corners, and half-space clearance:** Single-sided geometry is a 1-texel impulse in its signed face channel. Hardware 3D trilinear smears a 1-cell wall into a 2-cell axial tent (critical step size $s^* = (4/75)^{1/3} \approx 0.376$ for $\le 1\%$ worst-case phase leak on solid walls) and dilutes 2-way/3-way concave corners to `0.50` / `0.375` peak opacity unless axial coverage is restored where tent peaks cannot align. Coarse-mip self-occlusion clearance (`1.5 * pitch`) also requires confining cone diameter to the receiver half-space so broad mips do not lift samples past nearby walls or ceilings.
- **Falsifiable zero-skip tests:** Regression tests for voxel loop caps must place occupancy rails so every `8³` macro-brick along the ray is occupied in *every* traversed cascade (a rail whose transverse skew exceeds `8 * cell` leaves diagonal bricks empty, allowing `glossy_skip` to fire and false-pass an insufficient cap).

Call `settle` on stages and view history with the submission outcome.
`PrepareStage.settle(mut scene, finished)` finishes or discards the scene
attempt. A failed attempt leaves the previous particle state, temporal
history and GI atlas available for retry. Release each owner when done.

The shader pack supplies precision and trace variants.
The stage tests use [`sgl.gpu_mock`](../pkg/gpu_mock/README.md) to inspect recorded commands,
resource bindings, retries, allocation failures and handle lifetimes.

---

## Layer 5b · Ray producers, reflections, water, ocean, fog and transparency

### Ray producers and reflections

After scene preparation, call `RayProducersStage.encode` before tracing.
Pass its bake views to `MipChainsStage.refresh_from` on the same encoder
and scene attempt, before releasing or reusing the producer. The scene
owns shader programs and the portable BVH. The producer dispatches
emission bakes, displaced vertices and leaf updates. Scene settlement
keeps abandoned emission updates dirty. `Scene.encode_ray_updates`
records both operations for callers outside the stage sequence.

Create one `ReflectionsStage` per view. The stage fits its targets to the
render size and active methods as it records the frame.

1. After drawing receivers, call `mark` with the visible `PlanarPicture`
   list, including an empty list when none are visible. Pass the returned
   coverage mask to `PostFx.begin` for Crystal and to `resolve` for either
   screen-space method.
2. Call `complete` with the frame bindings and `ReflectionOptions`. Supply
   ambient visibility when available and set `receivers` when the surface
   layer was drawn. This culls probes, resolves deferred GI and writes
   the composite. Screen tracing reads this frame's `incident()` radiance.
   Draw transparency that contributes to it before resolving reflections.
   For a deferred GI capture, request `capture_light` and use `deferred_light()`.
3. Call `resolve` with the same pictures and the optional post-effect
   context. Crystal uses that context. Velvet builds its own filtered history
   and nearest-depth pyramid. It starts with surface depth or half-resolution
   blocker depth and reduces up to four levels per dispatch. Odd axes include
   the overlapping third texel. The culling pyramid stores farthest depth on
   a power-of-two grid and cannot supply those samples.
   Planar pictures overlay the result in place.
   World reflections need a source-ID attachment and the `ray_lit` group.
   They trace and denoise at the resolved `screen_space_reflections`
   resolution (`.Half` or `.Full`) before opaque composition. Committing
   a resolution switch resets world reflection history. Discarding it
   restores the previous history. With `observe`, copy the stage's `observation`
   totals after resolving. The returned view feeds transparent receivers.
4. Call `settle(submitted)` on the stage, post effects and view history.
   Velvet, World and Crystal retain the last submitted history when a
   plan or frame is discarded. Crystal also restores the prior trace
   resolution on cancellation and clears overlaid radiance on retry. Use
   `forget_inputs` when retiring bindings and `release` when done.

### Water, ocean, fog and transparency

- After `Scene.begin_frame`, encode `WaterStage` and `OceanStage` once
  before `PrepareStage.frame`. Use the primary camera and render size for
  the ocean footprint. Scene preparation alone uses CPU simulation.
  `sample_water` reads the last submitted surface in either mode.
  `water_surface_input` and `water_shore_input` return scene-owned shader
  resource IDs for the wave buffer and optional shore texture. The surface
  follows the current attempt and reverts on discard. Detach shader users
  before removing a field or clearing its shore mask.
  `OpaqueStage.project_water` takes the selected wave buffer for caustics.
- Call `FogStage.prepare` per view before creating frame bindings. Bind
  `volume()` as the fog texture. After depth and light culling, call
  `FogStage.encode` with the lit group, depth, aerial view (zero when
  absent) and clip plane (all zero when unused). Lighting, sky and
  transparent shaders composite the integrated volume and analytical fog.
- Call `TransparentStage.encode_sprite_depth` during the depth prepass.
  After opaque depth, use `encode_receivers` and `encode_volumes` and
  pass their results in `TransparentOptions`. Request surface and water
  targets for a visible water medium and volume targets for volume paths.
- For transparency in reflection sources, pass the incident view to
  `TransparentStage.encode`. For the final composite, leave `incident`
  at zero and supply resolved reflections. Set `reflectors` to the IDs
  whose planar pictures contributed to this view. Leave it empty for
  screen-space reflections alone. Pass the returned water span
  to `encode_heat` with the destination color. Heat snapshots the whole
  image and clips draws to the affected pixels.
- Settle fog and transparency with the submission result on every attempt.
  `PrepareStage.settle` commits or discards both simulations with the
  scene. If recording fails before preparation, discard the scene attempt
  directly. Release all four stages when retiring their owners.

Water simulation and the waterline pass use separate grids. See [`LICENSE-webgl-water.txt`](../pkg/r3d/LICENSE-webgl-water.txt) for the waterline shader attribution.

---

## Layer 5c · Camera effects, presentation and capture

`sgl.r3d` shares one [`sgl.post_fx`](../pkg/post_fx/README.md) context per
view between `.Crystal` SSR and `.Taa`. This DiligentFX temporal middleware
also supplies blue noise. [`sgl.upscale`](../pkg/upscale/README.md) selects
MetalFX or the AMD FSR 3.1.4 implementation in [`sgl.fidelity`](../pkg/fidelity/README.md).
Velvet SSR stays in R3D. [`sgl.display`](../pkg/display/README.md) owns the
exposure, depth of field, motion blur and presentation stages below.

Keep these stages per view. Each encode returns a borrowed target for the
next consumer. Settle each attempted stage and the view history with the
same submission result. On failure, discard the encoder and call
`settle(false)` before retrying. This preserves the last submitted temporal
images, exposure and sample count. Release the stages when retiring the
view. The linear owner `AntialiasingStage.release(move aa)` releases its
TAA history, FidelityFX upscaler or MetalFX scaler and associated resources.
Release the shared context separately with `PostFx.release(move fx)`.

- Include `aa.fsr_available()` and `aa.metalfx_available()` in the corresponding
  view capabilities before calling `EffectiveConfig.for_scene`. Resolve
  `ViewSizes` with `effective.fsr || effective.metalfx`. Preview history with
  `ViewHistory.begin(input, Jitter {}, origin, teleport)`. Pass that frame
  and `effective.temporal_mode()` to `AntialiasingStage.prepare`, along with
  the view’s mutable `Option<PostFx>` and whether Crystal is enabled. Use
  `aa.render_size()` for target allocation. MetalFX creates its scaler from
  the live textures on first encode. A failure disables MetalFX on that view
  and tries FSR with the same jitter. FSR creation failure during preparation
  selects scene-sized TAA immediately. If both upscalers fail during encoding,
  the frame uses the composite and later frames use scene-sized TAA. Supply
  its jitter to `FrameContext.prepare` with the same origin and teleport
  distance. Pass the scene, frame input, prepared frame context and the same
  mutable `Option<PostFx>` to `AntialiasingStage.encode`. It selects the TAA
  response from the frame. Off and SMAA pass the composite through unchanged.
- Call `ExposureStage.prepare_fixed(gpu, exposure)` before transparency and
  bind the returned view. Automatic exposure uses the last submitted value
  (initially 1.0). Call `encode` on the HDR composite with the same settings
  and pass the returned multiplier to FSR, HDR effects and post processing.
  Durations are in milliseconds. With subgroup support, exposure combines
  matching histogram bins within each subgroup and depth of field reduces
  tile extrema before updating workgroup atomics.
- Prepare `HdrEffectStage` with the scene and the frame's effect during
  scene preparation. It retains its own bindings and parameter snapshot
  through registration changes. Pass the prepared frame
  context to `encode` for its camera and primary sun. `DepthOfFieldStage`
  takes the effective configuration, near plane and depth. `MotionBlurStage` reduces
  motion into tiles and skips frames without valid history.
- Use `Presentation.resolve` with the completed AA mode and capture flag.
  Set `compact` only if RG11B10 float render attachments are available.
  `PostStage.encode` combines bloom, local exposure and tone mapping,
  then applies SMAA, FSR 1 upscaling and sharpening as selected. SMAA
  uploads the embedded PNG tables on first use and masks weights with
  Stencil8. See [`LICENSE-smaa.txt`](../pkg/r3d/LICENSE-smaa.txt), [`LICENSE-three.txt`](../pkg/r3d/LICENSE-three.txt) and
  [`LICENSE-khronos-tone-mapping.txt`](../pkg/r3d/LICENSE-khronos-tone-mapping.txt) for attribution.
- Use `PostOutput.texture` for automatic transfer by texture format.
  For a surface, pass its linear color-space flag to `PostOutput.surface`.
  Draw `OutlineStage` after presentation and before the HUD. Its unjittered
  selection mask and distance passes use output pixels for line width.
- For a progressive capture, feed the HDR composite and each
  `CaptureSample` to `AccumulateStage.encode`. Index zero starts a new
  sequence. Apply exposure and tone mapping only to the resolved target
  returned by the last sample.
- For diagnostics, call `FrameProbeStage.begin`, `observe` once per desired
  `ProbePoint`, and `coverage` for depth and identity. Pass a host-owned
  `MAP_READ | COPY_DST` buffer of `FRAME_PROBE_BYTES` to `finish`. The host
  maps the buffer after submission and controls in-flight readbacks.
