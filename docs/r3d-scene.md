# Retained geometry and scene state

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
prepared models. See [Layer 3c](r3d-rays.md#layer-3c--portable-scene-rays) for ray preparation and compute work.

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
