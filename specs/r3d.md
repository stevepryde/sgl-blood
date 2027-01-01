# Retained 3D rendering contract

[sgl.r3d](../pkg/r3d/README.md) records WebGPU work through `sgl.gpu.Driver`.
The game owns the device, queue, encoders, external targets, submission,
completion and mapping. Supply a matching device and queue throughout.
Use physical pixels, a right-handed camera and reversed depth in [0, 1].
The perspective helper puts the near plane at 1 and infinity at 0.

The retained contract lives in `sgl.r3d`. The same package exposes standalone
render stages, registries and GPU bindings under `sgl.r3d.low_level`.
[Custom pipelines](../docs/r3d-pipeline.md) follow the same device,
ownership and frame settlement rules. Scene registry storage, shader wire
layouts and upload scratch remain private.

The renderer delegates [temporal upscaling](upscale.md), [ambient occlusion](ao.md),
[atmosphere and probe filtering](sky.md), [directional and contact shadows](shadows.md)
and [display processing](display.md). R3D selects the scene inputs, records
the passes and settles them with the frame. It owns caster selection, the
scene backdrop, local shadows, ray tracing and TAA coordination.

## Asset import

- `sgl.r3d` and [`sgl.r3d.asset`](../pkg/r3d_asset/README.md) require no host capabilities.
  CPU import requires no FFI. It produces meshes, materials, images, lights and
  a rig. The renderer consumes that data through `Scene.add_asset`.
- `load_slice` accepts embedded content and rejects required external URIs.
  `load_with_reader` passes the original URI and a byte limit to the caller.
  The caller owns resolution policy and must bound reads. Data URIs and GLB
  chunks stay in the importer. Source charges include document bytes, resolved
  buffers (including BIN padding) and external or data URI images. Decoded
  content has a separate budget. A buffer must match its declared length.
- [`sgl.r3d.fs`](../pkg/r3d_fs/README.md) requires `.Fs` and no FFI.
  It resolves relative references under the document directory, rejects
  traversal and symlink components, and bounds reads. See [platform limits](#platform-limits).
- Convert punctual lights with `sgl.r3d.place_light(definition,transform)`.
  Instance transforms use `math.Mat4`. Pass `transform.matrix()` for a rig transform.

## Ownership and inputs

- A `Scene` owns content, GPU registries, binding layouts, samplers and
  submitted simulation state. Handles belong to their registry and include
  a generation. Removing an object invalidates its handle. Detach users
  before removing a referenced resource.
- A `Renderer` owns shared stages and a geometry pipeline cache. A `View`
  belongs to its creating renderer. Each camera needs its own view and
  temporal history. A Blood `ViewFrame` owns the view and borrows the
  external output through handles. Keep these owners alive across frames.
- `Renderer.render_parallel` and `Scene.prepare_view_parallel` accept caller
  tasks for CPU preparation. Workers read stable inputs and write disjoint
  scratch. The caller merges records and coverage in order and owns every
  driver call. Coverage history advances only on submission. Serial entry
  points require no scheduler.
- `Scene.set_transforms_parallel` applies local matrices in input order,
  including repeated handles. Preserve placement metadata and stop at the
  first invalid edit, retaining the successful prefix.
- Check positive dimensions against the device limits. A view has output,
  scene and render sizes. FSR and opt-in MetalFX use `fsr_quality` to set
  the render size below or equal to the scene size. MetalFX requires a
  compatible macOS Metal device and falls back to FSR on unsupported devices
  or scaler failure. Unsupported FSR falls back to TAA where the lens permits it.
  A lens without temporal support uses SMAA for a MetalFX request.
  An FSR dispatch failure uses the current composite and disables further FSR
  attempts on that view. Resize outside an open attempt.
  `View.set_output_format` also requires a settled view. Changing only
  the presentation format retains all temporal targets and history.
  The output must match the view. R8Unorm, R32Float, R32Uint, RGBA32Float,
  depth and integer IDs are copy-only diagnostics for this API.
- `Scene.move_origin(delta)` and `set_render_origin(world)` validate all
  placements before committing. Lights and live and baked specular probes
  retain double-precision world anchors. Rebase the authored probe transform
  and the last captured center independently. Invalid shifts change nothing.
- Author game callbacks in Slang and register the [compiled asset](../docs/r3d-examples.md#author-a-game-shader)
  through the scene. The offline compiler checks signatures, parameter offsets,
  resource access and bounded work. Supply the declared resources in order
  and pack parameter bytes using the generated layout. The scene checks
  the pass kind, selected backend payload, input kinds and binding budgets.
  Changes to shader inputs invalidate dependent pipeline specializations.
- `replace_shader(id,asset)` validates against the current input kinds.
  Equal parameter sizes preserve material values and history. Size changes
  stage zeroed current and previous buffers and groups for every user.
  A successful edit retains the ID and invalidates the shader’s raster and
  displacement programs. Failure preserves the old program and materials.
- `set_world_instance_model` commits placement and model together. Static
  instances reject deforming models. Matching joint and morph weight counts
  preserve the palette and recompute positions and bounds on the new mesh.
  Other layouts start with identity joints and zero weights. Failed edits
  preserve the instance, its allocation and model references.
- The importer builds an [animation rig](anim.md). Scene deformation
  consumes joint matrices and morph weights in the imported order.
  The caller supplies both slices before recording a frame.

## Scene upload budgets

- `estimate_asset_upload_bytes(asset)` sums decoded vertex, index, skin and
  morph delta streams once per mesh, including instanced meshes, plus the
  texture payloads written by import. RGBA uses both mip chains. BC7 uses
  one block chain shared by both views. Material buffers and later packed
  scene writes are accounted at upload time.
- Decals and cookies share an atlas. Colour and data have separate tiles
  with four-texel gutters and four-texel alignment. Detaching the final
  user leaves a tile resident. Removing its image frees the slot. Preparation
  writes only missing tiles. Compaction and growth copy active tiles on the
  GPU at all three mips. Keep the source textures through discard and replay
  their copies until submission.
  Sides are bounded by the device and 16,384. A failed rebuild is retryable.
  `estimate_decal_image_upload_bytes(id,data)` returns zero for a resident
  tile, otherwise the three padded mip payloads for that tile.
  Preload decal images and register representative light types before
  compilation. Images enable decal sampling while registered. A scene
  remembers rectangle lights, spotlights and cookies after their removal.
- `frame_upload_bytes()` counts scene content queue writes after construction,
  including edits before frame preparation and writes made before an error.
  Read it before successful finish or discard, which reset the counter.
  `reset_upload_bytes()` starts a new interval explicitly. Renderer passes,
  view buffers and GPU-to-GPU copies are outside the scene budget.

## One submission

1. Apply edits and supply a nonempty list of views. The first supplies
   the simulation camera, time, GI quality and diagnostic layer switches.
   Its `Settings.ocean` controls ocean simulation and water shading for
   every view. `SceneOptions.ocean` applies to standalone scene preparation
   outside the renderer. Each view supplies its camera, visibility mask and output.
2. Call `Renderer.render` once. It opens one scene attempt, prepares
   simulations and uploads, records ray producers, mip chains, deformation
   and GI, and encodes the views. Queue writes precede submission. Submit
   before writing the next frame's inputs.
3. After submitting, call `finish_frame` with the same scene and views.
   This commits scene history, simulation buffers and the views that ran.
   A stale attempt cannot finish a newer frame. A missing rendered view
   prevents completion. Keep the full list until settlement.
4. On cancellation drop the encoder and call `discard_frame`. Recording
   errors roll back the opened attempt. A new render supersedes a pending
   attempt on the same scene. A skipped view restarts when it returns.
   A cut, explicit reset, size change, scene switch or departure from
   visible water restarts history. A reset survives cancellation until
   submission. Planning never requests a reset. A superseded view omitted
   from the next list rolls back on reuse, resize, reset or release.
   Discarded frames never become the previous camera or advance exposure,
   sample count or submitted simulation state.
5. Use `compile` outside an attempt with a disposable encoder. Blood
   creates pipelines synchronously for the shared stages, reachable
   camera views, visible planar reflections and presentation passes.
   Explicit probe baking, live refresh and prefiltering are separate
   calls and compile on first use. Planning another scene preserves the
   current scene’s submitted GI atlas and partially refreshed cube.
   Discard that encoder. The pass preserves submitted history and queued
   transient content. Initial warmup keeps the pipelines used for temporal
   upscaling, reflections and visible mirrors without committing a sample
   or publishing a mirror. `Compilation.pipelines` counts cached geometry
   pipelines. `frame_pso_compiles()` counts successful `pipeline_3d` and
   `compute_pipeline_ex` requests during the latest render or compile,
   including shared stages, mirrors and all cameras recorded on that thread.
6. `Renderer.compile_step` runs a `CompilePlan` against the renderer's
   geometry cache outside a frame. The scene must use the renderer's device
   and queue. Each step spends at most its budget in pipeline misses.
   Switching renderers or scenes rechecks completed slots against the new
   cache. Stale shader revisions cannot count as ready. A failed slot stays
   pending. Call `CompilePlan.step` directly for a standalone cache.

## View dependencies and passes

A render texture is a scene-owned RGBA8 sRGB target. Match its size and
format. Two views cannot write the same render texture. The first view and
external outputs always run. A secondary texture producer runs only if
reachable from those views through visible emissive screens, including
screens visible in planar pictures. Render producers before consumers.
Within a feedback cycle use list order after outside dependencies. A
picture that has yet to render supplies its previous contents.

For each camera, prepare lists, shadows, sky and fog bindings. Cull and
record depth and lighting, including the late occlusion phase when active.
Before a split G-buffer, cull against sky depth only when the camera
list contains decals. Refine the light list against opaque depth.
Apply ambient occlusion and material outlines, integrate fog and measure
opaque coverage. Write masked sprite depth and motion before the receiver
and volume passes, then resolve reflections. Complete the incident source before tracing Crystal or Velvet
and the optional portable world path. Composite transparency and heat
before exposure, temporal processing, HDR effects, depth of field, motion
blur, presentation and the output-resolution selection outline.

A planar receiver names a scene plane. Only a visible front-facing plane
of a perspective view gets a picture. Use at most 255 distinct planes in
scene order. Crop the mirrored lens to the receiver bounds, use an
oblique near plane, exclude the receiver and stop at HDR composite.
For transmitting surfaces retain the crop's guard beyond the viewport
so displaced normals can see nearby offscreen geometry. At the texture
limit trim the guard while keeping the visible receiver and the selected
pixel density. Reflected views do not recurse.

The mirror, screen-space trace and environment supply alternatives for
the same specular lobe. An opaque mirror replaces the screen-space trace
on its receiver, including in the guard band. A transmitting surface
can also use a screen-space hit where its picture lacks coverage.
The remaining share takes a world-space hit where available, then probes
and sky. Voxel GI supplies diffuse bounce. On the share left by probes,
combine lit voxel radiance with the sky visible along the reflected
direction. Apply local occlusion once to that sum and the probes. Never
attenuate a resolved reflection or apply directional sky visibility to probes.

World-space reflections trace and denoise at the resolved
`screen_space_reflections` resolution (`.Half` or `.Full`), including
when hardware rays replace the screen trace. A committed resolution
switch resets world reflection history. Discarding the switch restores
the previous history.

Screen reflection receivers supply depth and normals before tracing and
shade only in the composite. Skip the transparent incident draw when no
other surfaces or effects contribute. With deferred GI, the composite can
reuse diffuse voxel transport on continuous 2×2 patches of the front receiver.
Keep material response and local lighting per pixel. Reject incomplete
patches, depth or normal discontinuities and mapped normals that need
a different geometric origin. Trace sky visibility whenever uncovered
reflection energy or an ambient floor requires it.

Record probe work after rendering, before submission. Capture six faces
about one center using capture visibility and the last submitted GI atlas
when available. Bakes use static geometry and static shadows. Live captures
include moving geometry. Hidden groups affect live faces only. Shadows use
the original visibility mask. Discarding a first refresh frees the slot.
Later cancellations keep the submitted faces for retry.
Prefilter seven levels. A live refresh may record all work together,
separate filtering, or advance one face per call. Only a submitted final
copy publishes the cube. Rebuilding the array invalidates GPU-only images
that have no saved CPU copy. A submitted copy into a retired array or a
reassigned layer leaves the probe dirty.

`refresh_next_dirty_probe` continues a live capture at the same origin,
then rotates through dirty probes in scene order. Publication commits the
lighting epoch from face zero. Edits through final submission keep the probe
dirty. Scene lighting, sky parameters, static or GI edits and origin changes
invalidate captures. Local lights affect direct lighting even when
`emits_into_gi` is false. Signal frame-input changes with `invalidate_live_probes()`.

## Refraction

`SurfaceMaterial.refraction` defaults to `.Volume`. Closed dielectrics use
the Snell ray through the authored `KHR_materials_volume` thickness, scaled
by the model. Use `.Surface` for open water and single-interface sheets.
These retain the material's sidedness and skip closed-volume exit layers.

For each refractive index, add the difference between the shaded and rest
Snell directions to the incident view ray. The rest normal is the mesh
normal before the material vertex callback, transformed into world space.
Limit travel along the view ray by the opaque depth behind the fragment and
the model-scaled thickness along the rest Snell direction. Use this same
distance for attenuation. A surface at rest preserves the projected
background. The Basic binding tier blends through without a frame copy.

## Water appearance

`WaterMedium.style` defaults to realistic. A preset supplies a surface
style, per-metre RGB extinction and linear RGB in-scattering. Replacing
only the style preserves the basin's optics, field and ocean. Validate
all style fields before changing the scene, including inactive controls.
Invalid values return `InvalidWaterMedium` and leave the old medium attached.

- All values must be finite. Linear RGB colours, strengths, emission,
  speed, depth bands, warp, glow, caustic base, patches and under-depth,
  cover roughness and sheen are nonnegative.
- Caustic scale, sharpness and spread, contour step, ripple softness
  and cover scale must be positive. Caustic jitter is in 0..0.5,
  rotation in −180..180 degrees and ripple reach in −1..1.
  Transmission, cutouts and the remaining blend controls are in 0..1.
- Only the air-facing top receives the style. Use basin-local XZ and
  height relative to the surface so moving the render origin preserves
  the pattern. Pattern time is elapsed seconds times flow speed.
  Use a projected pixel footprint, a 3×3 cell neighbourhood, up to three
  sparkle and four grit octaves, and six crack-wall steps.
- Both waterline variants retain one 256-byte style uniform per stage.
  Realistic water skips style packing, uploads and procedural shading.
  With valid temporal history, switching style marks entering rays as
  changed for one submitted frame. A discarded render preserves the
  prior style and path history even when queue writes already occurred.

## Capture, inspection and readback

- `View.diagnostic_target` borrows a single-sample copy source. Query after
  rendering and encode the copy before submission. Only views recorded
  in the active attempt expose targets. Once settled, a view can still
  expose its last submitted images if retained at its current sizes.
  Planning and cancellation never expose unsubmitted images. Reacquire
  handles after settlement, resize or another render or compile.
- `.Antialiased` is the linear RGBA16Float input to the HDR effect.
  TAA exposes the current render-sized history slot. FSR 3 and MetalFX
  expose their scene-sized outputs. Use the render-sized composite when
  the temporal resolve is bypassed or fails without another resolve.
  SMAA operates after tone mapping. `.HdrEffect` and `.DepthOfField` expose
  the linear RGBA16Float results of those stages only when active.
- `.Exposure` is the 1×1 R32Float multiplier. `.TemporalComposition` is the
  render-sized R8Unorm composition mask when temporal masks are written.
  `.DynamicGiLight` requires deferred GI and `capture_dynamic_gi_light`
  and returns render-sized RGBA32Float. `.AmbientOcclusion` returns the
  current render-sized R32Uint visibility words when AO runs. Bits 0–15
  encode UNORM16 visibility. Bits 16–31 hold octahedral SNORM8 XY for the
  bent normal, with X byte 0x80 indicating no bent normal.
- `CaptureSession` owns a dedicated scene and renderer. Evaluate samples
  in index order and submit each independently. A new sequence starts at
  zero. Keep the first sample’s GI atlas across the shutter and through
  retries. An intermediate submission advances only the HDR mean. The final
  sample resolves to linear RGBA16F before exposure and presentation and
  commits the scene. Discard and retry the same index on cancellation.
  Warmup records one single-sample preview per supplied encoder.
- A frame probe uses a host-provided 640-byte staging buffer. Decode
  completed data with `FrameProbeReport.read`. Ray totals use
  `RAY_TOTAL_BYTES` and `RayWork.read`. Requested totals are cleared when
  tracing is inactive. Geometry statistics require a prepared camera list.
  Use separate buffers for
  in-flight attempts. Timestamp pairs are optional. Resolve after GPU
  completion on Metal and convert ticks using the host's nanoseconds per
  tick. Overlapping intervals contribute only time beyond the last end.
- Read single-sample textures with copy-source usage. Rows round up to
  256 bytes. Map the staging buffer after submission. `read.decode(output,bytes)`
  checks the format and dimensions against the source and reports
  `FormatMismatch` or `DimensionMismatch`. `read.decode_hdr(bytes)` requires
  an RGBA16F source. Output decoding
  returns tightly packed opaque sRGB RGBA8 from RGBA8, BGRA8, RGB10A2 or
  RGBA16F. Specify whether stored RGB already has the sRGB transfer.
  HDR decoding preserves four linear half-float channels as f32. Unmap
  before releasing the staging buffer. The host owns PNG file I/O.
- `ReadbackRing` cycles through 1–8 slots (depth clamped, default 3) on
  one device. Each slot allocates on first use or a size or format change.
  The host completes mapping and unmaps before slot reuse or release.
  Diagnostic decoders replace caller-owned vector contents in row order.
  RG32Uint yields two u32 words per pixel (object index + 1, primitive,
  with zero object for background). Depth32Float yields view distance
  (near / depth, infinity at zero, or far to near for orthographic).
  RGBA16Float yields base world normal XYZ from signed octahedral RG.
  CPU `decode_diagnostic_normals` uses IEEE-754 `f32` normalization with
  absolute error <= 1e-5 per component relative to GPU `rsqrt`. If either R
  or G is non-finite, the result is `[0.0, 0.0, 0.0]`.
  `Readback.decode_source_ids`, `decode_depth` and `decode_normals` require
  RG32Uint, Depth32Float and RGBA16Float respectively. A wrong format
  returns `FormatMismatch` before reading bytes or changing the output.

## Platform limits

Protect external glTF directories against concurrent symlink replacement
or load self-contained bytes ([#6](https://github.com/stevepryde/sgl-blood/issues/6)).
Hardware queries require an enabled native ray-query device, nonzero
acceleration structure limits, scene ray data and a view that opts in.
Build the TLAS after deformation. Commit BLAS builds and coverage counts
only on submission. Keep using the original BLAS until its compacted copy
finishes on the GPU. The portable BVHs cover rigid geometry outside the
TLAS and remain available to software views in a mixed submission.
When moving membership and layout are unchanged, refit affected leaves
and ancestors from exact bounds. Rebuild on invalidation or when the
surface-area estimate exceeds twice its value at the last build.
Disable ray data consistently on both scene and models to omit them.
