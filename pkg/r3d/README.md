# sgl.r3d

Retained 3D PBR renderer and glTF scene importer in Blood.

Content, shader assembly and record packing use pure Blood.
Compile [game callbacks](../../docs/r3d-examples.md#author-a-game-shader)
and [custom ray passes](../../docs/r3d-trace.md) from Slang into Blood assets.
GPU resource and pipeline creation use [`sgl.gpu.Driver`](../gpu/README.md).
File entry points use `std.sys.Fs`; applications that already have bytes can
import assets without providing a filesystem.

- **Contract:** [`specs/r3d.md`](../../specs/r3d.md)
- **Pipeline & layer internals (Layers 2a–5c):** [`docs/r3d-pipeline.md`](../../docs/r3d-pipeline.md)
- [Runnable examples by rendering feature](../../docs/r3d-examples.md)

## Rendering a frame

Keep one `Scene` for the world, one `Renderer` for shared stages, and one
`View` per camera. A `ViewFrame` owns its view so the same list can carry
camera history across submissions. The host supplies an `UploadContext`, a
single-sample `ViewTarget`, and a command encoder. This excerpt uses
unqualified names from `sgl.r3d`.

```blood
let scene = Scene.new(gpu,SceneOptions {})?
errdefer Scene.release(move scene)
let renderer = Renderer.new(gpu)?
errdefer Renderer.release(move renderer)
let settings = Settings.default()
let views = Vec.new<ViewFrame>()
errdefer release_views(move views)
let view = View.new(renderer,gpu,target.format,target.size,1.0,settings)?
views.push(ViewFrame.new(move view,FrameInput.new(move camera),settings,
    .External(PostOutput.texture(target))))

// Populate the scene and update views[0].input for this frame.
renderer.render(mut scene,encoder,mut views)?
// Submit the encoder on gpu.queue before committing the frame.
let finished = renderer.finish_frame(mut scene,mut views)

// At shutdown, after settling the final frame.
release_views(move views)
Renderer.release(move renderer)
Scene.release(move scene)
```

If submission is cancelled, drop the encoder and call
`renderer.discard_frame(mut scene,mut views)`. A false finish means the
attempt was superseded or the scene or views did not match. Keep all
rendered views through settlement. A recording failure rolls back the
attempt. Rendering again supersedes a pending attempt on the same scene.
Resize with `views[0].view.resize(size,scale,settings)?` between attempts.
Replace the external target too. Use `reset_history()` on a camera cut.
For a format-only switch, call `view.set_output_format(target.format)?`
between attempts and replace the output. This preserves camera history.
Read the selected format with `view.output_format()`.

Use `scene.move_origin(delta)?` for relative shifts or `set_render_origin(world)?`
for an absolute origin. Both rebase lights and specular probes with instances.
Use `add_world_light(light,world)?` and `set_world_light(id,light,world)?` for
absolute f64 positions.

- The first view drives simulation and GI. Its `Settings.ocean` selects
  ocean quality for all cameras, including water shading. Standalone scene
  preparation uses `SceneOptions.ocean`. Add cameras with
  `.RenderTexture(id)` to feed emissive screens. Match the scene texture's
  size and use `.Rgba8UnormSrgb`. The renderer orders visible producers
  before consumers and skips unreachable ones. Use `view.stats()` for
  order, history, active AA, cascades and camera geometry counters.
- `renderer.compile(mut scene,encoder,mut views)?` creates pipelines
  synchronously. Run it once during loading with the populated scene,
  camera, settings and output format you intend to draw. As in
  [host_smoke](../../examples/host_smoke/main.blood), use a separate
  encoder and drop it even on error. The first frame reuses the warmed
  pipelines for shared stages, reachable cameras, visible mirrors and presentation.
  Probe baking, live refresh and prefiltering compile on first use.
  Planning preserves submitted history, GI and any paced refresh in progress.
  View and renderer errors use `SceneError`.
- For known geometry variants, add each `PipelineKey` to a `CompilePlan`.
  Call `renderer.compile_step(scene,mut plan,2)?` between frames until it
  returns `.Ready`. This example allows two cache misses per call. Cache
  hits are free. No encoder is needed. Rebuild keys for replaced shaders.
- Register planar receivers on the scene. The renderer records clipped
  mirror views automatically. `planar_reflections()` reports the last
  submitted pictures.
  Between render and submission, call `bake_probe` for an owned prefiltered
  cube or `refresh_specular_probe` for a live scene slot. Repeat a paced
  refresh on subsequent frames until `.Published`. Finish that frame to
  commit the copy. Bakes include static geometry and shadows. Live
  refreshes include moving objects and hide groups only in the faces,
  keeping their shadows. Release a baked cube after its last use.
  To schedule live captures automatically, call
  `renderer.refresh_next_dirty_probe(scene,encoder,input,settings,pace)?`
  once per frame. It returns `.Some((id,status))` or `.None` when clean.
  Call `scene.invalidate_live_probes()` when changing sky, environment or
  sun through frame inputs.
- For optional diagnostics, set `ViewFrame.probe_buffer` or `ray_buffer`
  and the corresponding diagnostic switch. Decode completed bytes using
  `FrameProbeReport.read` or `RayWork.read`. Supply a query set and query
  capacity in `ViewFrame.timing` for camera culling, geometry and lighting.
  Call `begin_frame` before recording and `decode` with resolved ticks
  and the device timestamp period before reusing that timing slot.

### Water surfaces

Use a lit transmissive surface with blended alpha that receives screen-space
reflections. Give the basin its minimum and maximum corners in render metres.
The maximum Y is the still water level. This example sets the synthwave grid
to 30 degrees and half speed.

```blood
let water = WaterMedium.synthwave(surface,bounds)
water.style.caustic_turn_degrees = 30.0
water.style.flow_speed = 0.5
scene.set_water_medium(.Some(move water))?
```

`WaterMedium.new(surface,bounds)` uses realistic optics. Choose both optics
and appearance with `WaterMedium.preset(surface,bounds,preset)`. The eight
entries in `WaterPreset.ALL` are `.Realistic`, `.CelShaded`, `.UkiyoE`,
`.Bioluminescent`, `.Synthwave`, `.Lava`, `.Ice` and `.Swamp`. To keep an
existing basin's optics and waves, change its `style` with `preset.style()`
or a custom `WaterStyle`, then call `set_water_medium` again.

Start with `surface_caustics` for light lines, `caustic_jitter` for cell
irregularity, `contour_lines` for inked waves, `emission` for glowing
slopes or `floating_cover` for crust, snow or leaves. Colours are linear
RGB. Set `flow_speed` to zero to freeze the pattern. Waves from a water
field or ocean continue independently. See the [controls](water_style.blood)
and the [Wobble FX](LICENSE-wobble-fx.txt) and
[Hash without Sine](LICENSE-hash-without-sine.txt) notices.

### Hardware ray queries

Set `Settings.hardware_ray_tracing` to `true` on a native host that
supports ray queries (Metal, Vulkan or Direct3D 12).
World reflections and direct GI visibility use the scene TLAS when available.
Set `ray_traced_shadows` to `true` to trace the shadow mask as well.
The renderer builds acceleration structures after deformation. If recording
these stages yourself, call `PrepareStage.encode_acceleration_structures`
after `DeformStage.encode` and before the first tracing pass.

`scene.ray_tracing_stats()` reports the last submitted frame. `hardware`
counts TLAS instances and `portable` counts rigid instances covered by the
software path. `left_out` counts instances excluded by capacity or allocation
failure, including rigid instances also counted in `portable`. Deforming
instances have no portable tree. Discarding a frame preserves the prior counts.

### Offline capture and pixel readback

Create `CaptureSession.new(gpu,options,output,settings,move input)?` and
populate its independent `scene`. Each `warmup` records one preview.
Before starting a sequence, `compile(encoder,request,move input,settings)?`
can prepare the first camera sample and the display passes on a disposable
encoder. Keep GI settings fixed across samples. They share the first atlas.
For each sample, call `capture(encoder,request,index,move input,settings)?`
with the same request and consecutive indices starting at zero. Submit
and call `finish_frame()` for each sample. On cancellation call
`discard_frame()` and retry that index. The final sample returns the
linear HDR mean as a borrowed target and records exposure and presentation.
End with `CaptureSession.release(move session)`.

To save pixels, create the texture with copy-source usage and include the
texture handle in the target. Record `Readback.encode(gpu.device,encoder,target)?`
after drawing, then submit and map `read.buffer` for `read.bytes` bytes.
Pass the padded mapped bytes to `read.decode(output,bytes)?` with the
`PostOutput` used for rendering. The readback checks format and dimensions.
For raw bytes without a readback owner use
`decode_output_bytes(bytes,target.size,target.format,stored_srgb)?`.
Set `stored_srgb` when the texture already contains sRGB-encoded values.
Use `frame.rgba8` directly or call `frame.encode_png()?`. For the HDR mean,
use `read.decode_hdr(bytes)?` to preserve linear float RGBA.
Unmap on the host and call `Readback.release(move read)`. Both native and
WebAssembly hosts use the same decoders.

For repeated copies, use `ReadbackRing.new()` and
`ring.encode(device,encoder,target)?` to get `(buffer,bytes,pitch)`.
Unmap each slot before reuse and call `ReadbackRing.release(move ring)`
at shutdown.

After `renderer.render` and before submission, borrow the current image with
`view.diagnostic_target(kind)`. Pass the returned target directly to either
readback API. Use its own size, which can differ from the presentation size.
Request it again each frame. A skipped view or inactive stage returns `.None`.

- `.Antialiased` yields linear RGBA16Float after temporal AA or upscaling,
  before HDR effects. Without a temporal resolve it yields `.Composite`.
  SMAA runs later. Use `read.decode_hdr(bytes)?` for these targets and for
  `.HdrEffect` and `.DepthOfField` when their respective stages ran.
- `.TemporalComposition` gives the R8Unorm composition mask. Divide each
  byte by 255 for coverage. `.AmbientOcclusion` gives R32Uint words with
  visibility in the low 16 bits, scaled by 65535.
- `.Exposure` holds one R32Float multiplier. Enable
  `settings.diagnostics.capture_dynamic_gi_light` for `.DynamicGiLight`
  when using deferred GI. Its four channels are 32-bit floats. Read these
  raw formats from mapped bytes using the readback's padded row pitch.
- Request `.Depth`, `.Normal` or `.SourceId` for surface details.
  Set `settings.diagnostics.capture_source_id` to request the ID attachment.

For a single `Readback`, use `read.decode_source_ids(bytes,mut ids)?`,
`read.decode_depth(bytes,near,far,orthographic,mut depths)?` or
`read.decode_normals(bytes,mut normals)?` to check the source format.
For ring slots, pass padded bytes, target size and reusable vectors to
`decode_diagnostic_source_ids`, `decode_diagnostic_depth` (also takes
`near,far,orthographic` before the vector) or `decode_diagnostic_normals`.

## Loading a scene

```blood
fn read_model(bytes: [u8]) -> sgl.r3d.Asset fails { sgl.r3d.Error } {
    let limits = sgl.r3d.LoadBudget.new(67108864, 268435456)?
    sgl.r3d.load_slice_with_options(bytes, sgl.r3d.LoadOptions { budget: limits })?
}
```

- `load_slice` reads GLB or glTF JSON with embedded buffers and images.
  `load` and `load_with_options` also resolve relative files under the
  document directory. Parent segments, schemes and symlink components in
  external references are rejected. The loader checks each component with
  `lstat`, checks the resolved path against the canonical directory, then
  opens the final file with `read_regular_bounded_nofollow`. Blood 0.0.26
  lacks descriptor-relative `openat` traversal in `std.sys.Fs`. A concurrent
  writer can swap a parent directory for a symlink between the checks and
  open ([#6](https://github.com/stevepryde/sgl-blood/issues/6)). Use a directory protected against concurrent changes or
  load self-contained bytes with `load_slice`.
- `LoadBudget` tracks source bytes and decoded bytes separately. Each cap
  defaults to 4 GiB natively and 1 GiB on WebAssembly. These limits cover
  inputs and decoded content. Temporary decoder storage and allocator
  capacity can increase peak memory. Image sides are limited to 16,384.
- `LoadOptions.images` replaces images by document index. An absent entry
  or `.Decode` uses the authored image. `nodes` optionally selects mesh
  nodes by name. For dynamic selection, `load_adapted` and
  `load_slice_adapted` accept inline callbacks for image sources and mesh
  inclusion. Blood closures must be passed at the call site. Unused images
  retain their indices and appear in `Asset.ignored`.
- The default scene, or the first scene, supplies the mesh and light
  placements. Rigid geometry is baked into world space, including reflected
  winding. Skinned vertices stay in bind space. Compatible primitives batch
  by material, skin use, morph bindings and UV span. Instanced meshes stay
  local with a world transform per placement. Use `PunctualLight.place` on
  each light definition with its placement transform.
- Triangle strips and fans become triangle lists. Missing normals are
  generated from area-weighted faces. Missing tangents for normal maps,
  clearcoat normals and anisotropy use MikkTSpace by default, with mirrored
  seams split across all vertex and deformation streams. A welded fan above
  1,024 corners cannot be framed. Anisotropy requires a usable frame.
- The importer handles core metallic-roughness materials, texture transforms,
  unlit, emissive strength, IOR, specular, clearcoat, iridescence, sheen,
  transmission, volume, dispersion, anisotropy, diffuse transmission and
  bump maps. Unknown required extensions fail. Unsupported optional
  extensions are reported in `Asset.ignored`.

### Streaming and live edits

Use `estimate_asset_upload_bytes(asset)` for decoded mesh staging plus
texture uploads. Call `scene.estimate_decal_image_upload_bytes(id,data)?`
with `false` for colour or a spot cookie and `true` for data maps. Detached
tiles remain resident until removal or repacking. Read actual scene writes
with `scene.frame_upload_bytes()` before finish or discard. Both reset the
count, as does `scene.reset_upload_bytes()`.

`scene.set_world_instance_model(id,model,move placement)?` keeps the
instance ID and reapplies compatible skin and morph poses.
`scene.replace_shader(id,source)?` keeps the shader ID and input resources.
Material parameters survive a same-size edit and reset to zero on resize.
Both operations leave existing content intact on failure.

## Other CPU APIs

`Settings.default()` and the per-option resolution methods select quality
tiers. `FrameInput.new` takes a camera. `perspective` uses a right-handed,
infinite reversed-Z projection. Pass scene descriptions and typed IDs to the
retained scene APIs below.

`Image.load` reads PNG, JPEG or KTX2. `Rgba8MipChain.new` builds separate
linear-light colour and raw data chains using area weighting, with linear
alpha in both. `Rgba8MipChain.fit(src, srgb, max_side)` returns just the first
level that fits a positive side limit, filtering only the requested chain.
`CompressedImage.from_ktx2` validates block-aligned BC7,
ETC2 RGBA8 and ASTC 4×4 chains, including Zstandard storage.
`decode_level_0` decodes BC7 or returns a supplied ETC2/ASTC companion.
Meshopt vertex, triangle and sequence streams and attribute filters support
both EXT and KHR compressed views. See [the meshoptimizer notice](LICENSE-meshoptimizer.txt).

## Character rigs

The glTF importer populates `Asset.rig` with an `sgl.anim.Rig`. Add
`Dep { name: "sgl.anim" }` to sample clips, solve IK or simulate springs.
See [character animation](../anim/README.md) for the update order. Pass
the resulting joint palette and morph weights to the scene before rendering.

```blood
pose.joint_matrices(asset.rig,mut palette)?
scene.set_instance_deformation(id,palette.matrices(),pose.morph_weights)?
```

`VRMC_springBone` 1.0 imports into `asset.rig.springs`, including unskinned
joints, centers, collider groups, spheres and capsules. The extended collider
extension supports shape overrides and planes. Optional unsupported versions
are reported once in `Asset.ignored`. Optional inside colliders retain their
base shape. Required unsupported versions or inside colliders fail to load.

## Scene content, custom shaders, and lower-level layers

For details on world content registries (lights, decals, light/probe grids,
sprites, particles, specular probes, planar reflectors, water fields, ocean,
scatter), compiled game shader registration, portable two-level BVH scene rays,
view caches, and individual render stages (Layers 2a–5c), see
**[R3D Pipeline & Layer Internals](../../docs/r3d-pipeline.md)**.

## Checks

Run from the workspace root.

```sh
blood check
blood lint sgl.r3d
BLOOD_NO_VERDICT_CACHE=1 blood test sgl.r3d
```
