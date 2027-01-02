# Views and draw lists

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
