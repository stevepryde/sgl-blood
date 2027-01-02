# Reflections, water and post-processing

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
