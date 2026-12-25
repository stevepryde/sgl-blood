# sgl.r3d

Content, animation, WGSL composition and record packing use pure Blood.
GPU creation and shader validation use `sgl.gpu.Driver`. File entry points
use `std.sys.Fs`. Applications
that already have bytes can import assets without providing a filesystem.

## Rendering a frame (Layer 6)

Start with the [3D rendering contract](../../specs/r3d.md). Keep one
`Scene` for the world, one `Renderer` for shared stages, and one `View`
per camera. A `ViewFrame` owns its view so the same list can carry camera
history across submissions. The host supplies an `UploadContext`, a
single-sample `ViewTarget` and a command encoder. This excerpt uses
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

- The first view drives simulation and GI. Its `Settings.ocean` selects
  ocean quality for all cameras, including water shading. Standalone scene
  preparation uses `SceneOptions.ocean`. Add cameras with
  `.RenderTexture(id)` to feed emissive screens. Match the scene texture's
  size and use `.Rgba8UnormSrgb`. The renderer orders visible producers
  before consumers and skips unreachable ones. Use `view.stats()` for
  order, history, active AA, cascades and camera geometry counters.
- `renderer.compile(mut scene,encoder,mut views)?` creates pipelines
  synchronously. Use a separate encoder and discard it. Compilation
  covers shared stages, reachable cameras, visible mirrors and presentation.
  Probe baking, live refresh and prefiltering compile on first use.
  Planning preserves submitted history, GI and any paced refresh in progress.
  View and renderer errors use `SceneError`.
- Register planar receivers on the scene. The renderer records clipped
  mirror views automatically. `planar_reflections()` reports the last
  submitted pictures.
  Between render and submission, call `bake_probe` for an owned prefiltered
  cube or `refresh_specular_probe` for a live scene slot. Repeat a paced
  refresh on subsequent frames until `.Published`. Finish that frame to
  commit the copy. Bakes include static geometry and shadows. Live
  refreshes include moving objects and hide groups only in the faces,
  keeping their shadows. Release a baked cube after its last use.
- For optional diagnostics, set `ViewFrame.probe_buffer` or `ray_buffer`
  and the corresponding diagnostic switch. Decode completed bytes using
  `FrameProbeReport.read` or `RayWork.read`. Supply a query set and query
  capacity in `ViewFrame.timing` for camera culling, geometry and lighting.
  Call `begin_frame` before recording and `decode` with resolved ticks
  and the device timestamp period before reusing that timing slot.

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
  opens the final file with `read_regular_bounded_nofollow`. Blood 0.0.22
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

## Other CPU APIs

`Settings.default()` and the per-option resolution methods select quality
tiers. `FrameInput.new` takes a camera. `perspective` uses a right-handed,
infinite reversed-Z projection. Pass scene descriptions and typed IDs to the retained scene APIs below.

`Image.load` reads PNG, JPEG or KTX2. `Rgba8MipChain.new` builds separate
linear-light colour and raw data chains using area weighting, with linear
alpha in both. `CompressedImage.from_ktx2` validates block-aligned BC7,
ETC2 RGBA8 and ASTC 4×4 chains, including Zstandard storage.
`decode_level_0` decodes BC7 or returns a supplied ETC2/ASTC companion.
Meshopt vertex, triangle and sequence streams and attribute filters support
both EXT and KHR compressed views. See [the meshoptimizer notice](LICENSE-meshoptimizer.txt).

## Animation and IK

`Rig.node_index(name)` and `Rig.morph_index(node,name)` return a unique
match or `.None`. Use `Pose.rest(rig)` for initial values and reuse the pose,
`IkWorkspace.default()` and `JointMatrices.new()` across frames. For example,
given an imported clip and a compiled spring solver, update in this order.

```blood
pose.sample(rig,clip,time,.Loop)
let _ = pose.solve_look_at(rig,aim,target,1.0,mut workspace)
springs.step(rig,mut pose,world,wind,dt)
pose.joint_matrices(rig,mut palette)?
```

- `sample` resets to rest before applying step, linear or cubic spline
  channels. `.Clamp` holds endpoints and `.Loop` wraps at `clip.duration()`.
  Use `set_rest` on frames without a clip.
- `blend` and `blend_masked` crossfade local transforms and morph weights.
  `BoneMask.all`, `none` and `subtree` create masks. Setters and `invert`
  mutate in place. Morph weight is independent of the node subtree.
- `add` and `add_masked` take a source and reference pose and allow signed
  weights. To reuse deltas, call `source.convert_to_additive(reference)`
  once, then `pose.add_additive(source,weight)` or
  `pose.add_additive_masked(source,mask,weight)`. Blood 0.0.22 flags
  `make_additive` as a constructor name, so the in-place conversion uses
  `convert_to_additive`.
- `node_global` queries asset space. `solve_two_bone_ik` takes a
  `TwoBoneIk`, asset-space target and pole, weight and mutable workspace.
  It preserves intervening nodes and rejects singular or nonuniform scale.
  `solve_look_at` takes parent-first `LookAtBone` entries with local axes
  and yaw and pitch limits in radians. Both return whether they solved.
- Read `palette.matrices()` in joint order. Call `pose.local_matrices(mut locals)`
  and `rig.joint_matrices(locals,mut palette)` for a separate local matrix
  buffer. A count mismatch or missing node clears the output and fails
  with `RigError`.

## Spring bones and cloth

`VRMC_springBone` 1.0 imports into `asset.rig.springs`, including unskinned
joints, centers, collider groups, spheres and capsules. The extended collider
extension supports shape overrides and planes. Optional unsupported versions
are reported once in `Asset.ignored`. Optional inside colliders retain their
base shape. Required unsupported versions or inside colliders fail to load.

Use `SpringBones.from_rig(rig,sheets)?` for authored springs or
`SpringBones.new(rig,chains,sheets,colliders)?` for manual chains.
`Chain.from_root` follows single children to a fork or leaf. A positive
`tip` adds a terminal segment. A `Sheet` links adjacent chains by index,
optionally closing the loop or adding shear diagonals. Lengths and radii
are local, forces are in world space and `max_angle` is in radians.

Supply a fresh animated pose each frame. The solver runs at 60 Hz, caps
each call at eight ticks and interpolates the pose between ticks. Use
`reset()` after a teleport. Invalid simulation inputs reset motion without
writing partial rotations. Blood callbacks are inline at the call site.

```blood
springs.step_with(rig,mut pose,world,{ chain,root => wind_at(chain,root) },dt)
springs.step_with_bones(rig,mut pose,world,dt,{ sample => wind_at(sample.chain,sample.tail_world) })
```

Use one stepping method per frame. The first callback runs once per active
chain per tick in authored order. The second receives a `SpringBoneSample`
per simulated bone with its index, chain fraction, world tail and velocity.
The solver adapts [Godot Engine code](LICENSE-godot.txt).

## Motion matching and actions

Use a fixed 60 Hz clock. A `MotionRoot` gives world position in metres and
yaw in radians about +Y, with zero facing +Z. Bind distinct rig nodes in
database order, hips first. Supply left then right `MotionFoot` bindings.
Each specifies a leg chain, signed knee axis, shoe-to-ankle rotation, three
sole points (heel, ball, toe), half width and clearance. Keep ancestors of
the hips at rest and the leg chains at positive uniform scale.

Build a `MotionTake` from at least two `MotionFrame` samples and frame-major
unit quaternions. Hip translation and rotation use the moving heading
frame. Other rotations are parent-local. Each grounded frame supplies
two support scores in 0..1. Use `.None` for flight to release both feet.

```blood
let bytes = sgl.r3d.MotionDatabase.bake(rig,joints,feet,takes)?
let db = sgl.r3d.MotionDatabase.from_bytes(bytes,joints.len())?
let actor = sgl.r3d.CharacterAnimator.new(db,rig,joints,feet)?
let hooks = sgl.r3d.FlatFloor {}
let root = sgl.r3d.MotionRoot {}
let intent = sgl.r3d.MotionIntent.new(root.yaw)

// Once per simulation tick
let path = intent.update(root,direction,speed,.None)
let step = actor.tick(rig,root,path,mut hooks)?
root = step.root
actor.pose().joint_matrices(rig,mut palette)?
```

Bake outside the frame loop. Takes need continuous yaw, root Y of zero,
support on every frame and no warp window. At least one take must have
37 frames. `to_bytes()` returns the original padding-free little-endian
SGMM v1 image. Matching searches every eight ticks using a two-level
AABB index, predicted targets 12, 24 and 36 ticks ahead and feedback
from the last solved pose. Blending retains the two poses before IK.

- For direct steering use `MotionTrajectory.from_velocity` or supply
  `next` and three world-space `future` targets. Pass the resolved root
  back on the next tick. Use `reset()` on teleport.
- `set_adaptation` controls terrain reach, stride, orientation and slope.
  `CharacterHooks` uses mutable generic dispatch. Implement all seven
  methods for a custom world. Generated gait queries `path_height`,
  actions query `warp_target`, then `resolve` returns the actual root.
  Apply pose changes in `layers`, supply `floor_height` per probe and
  world-space `HandTarget` values in `hands`, then finish in `secondary`.
  Keep the rig and pose layout fixed. `FlatFloor` supplies a level floor
  at Y=0 and leaves motion unchanged.
- `play`, `play_from` and `cancel_action` preserve outgoing velocity.
  `with_warp_window` selects an action interval by original frame index.
  `set_locomotion` switches databases with the same joint order.
  Bind optional SGTN v2 weights with `MotionTransitionModel.from_bytes`
  and `actor.with_transition_model(model)?` before the first tick.
- Blood owns copies of database, take and model data at binding or
  playback selection. Selecting byte-identical SGMM data keeps the
  cursor. Ordinary warmed ticks reuse actor storage. Planning a new
  action or footwork sequence allocates its samples.

## Generated bipeds

`sgl.r3d.biped.Model.from_bytes` reads SGBP v2. Its length-delimited
sections contain a JSON profile, gait and transition weights, then
optional refinement, gesture, footwork and action networks. The profile
must match all 22 named joints, their hierarchy and global rest frames.

```blood
let model = sgl.r3d.biped.Model.from_bytes(bytes)?
let controller = sgl.r3d.biped.Controller.new(model,rig,root)?
let terrain = sgl.r3d.FlatFloor {}
controller.move_towards(direction,speed)
let step = controller.tick(rig,terrain)?
controller.pose().joint_matrices(rig,mut palette)?
```

Use `face` for strafing, `set_crouch` for posture, `steps`, `pivot` and
`jump` for footwork, and `perform` or `perform_at` for named actions.
`set_layers` selects natural motion, `set_idle` binds an idle clip,
`set_gesture` supplies a reach and `equip` enables one- or two-hand carry.
Implement `Terrain` for custom height, path height, guidance and walkability.

For direct control, `model.bind(rig)?` returns an animator and a `Body`.
Use `body.joints()`, `body.feet()` and `body.anchors` for the mapped
geometry. Optional `refiner`, `gestures`, `footwork` and `actions(rig)?`
provide separate actor state. `Footwork.plan_series` takes a `Request<T>`
and an inline step selector. `Crouch.update` and `Handoff.finish` take
`CrouchInput` and `Demand` respectively to name their boolean options.

See the [sgl-tech](LICENSE-sgl-tech.txt) and
[Motion-Matching](LICENSE-motion-matching.txt) licenses.

## Shared shading library (Layer 2a)

The shared files in [shaders](shaders/) embed all 157 WGSL sources from
`sgl-3d/src/shading`, including comments and license headers. The three
reflection source completion shaders come from `stages/reflections`.
[shading_modules.blood](shading_modules.blood) lists the sources and their
ordered dependencies. Some modules are fragments that need a stage's
bindings or a provider supplied by the calling program.

```blood
let geometry = sgl.r3d.geometry_program(.Instance, .Camera(.ShadowMask),
    .Extended, .Default, true, sgl.r3d.Modifiers { detail: true })
let portable = sgl.r3d.compose_trace([sgl.r3d.ray_trace_root(.None)], false)
```

- `compose` emits each dependency once, before its first user, and moves
  WGSL enable directives to the front. `compose_with` substitutes module
  bodies. `compose_precision` specializes the low-precision alias.
- `geometry_program` and `caster_program` choose material, shadow, water
  and instance providers. Scatter materials do not render material outlines
  (matching upstream `scatter.rs`); for WGSL composition hygiene, combining
  `.Scatter` with outline modules routes `ink_vs` through `raster_object`
  so group 1 binding 0 does not conflict.
- The other builders cover portable and hardware rays, deferred GI,
  sky layers, displacement, emission, glow and HDR effects. Game shader
  text is supplied by the caller. These functions do not validate user
  shaders or create GPU resources.

### Uploads

Use `record.pack_bytes()` for one record or `record.write_bytes(mut out)`
to append to an existing byte vector. Each type's `BYTE_SIZE` is the
serialized stride. The packers write little-endian words, explicit padding
and column-major matrices. Use `matrix_columns` for a `math.Mat4`.
Vertex buffers use their attribute offsets and strides, including the
76-byte glow vertex. Scene vertices use `PackedVertex.new` with a mesh UV
rectangle, a compressed quaternion frame and sRGB color in seven words.

[Layout tests](shading_layout_tests.blood) exercise field offsets against
Naga and Rust layouts. [Program tests](shading_tests.blood) use digests of
upstream debug-build WGSL, where the Rust embed macro retains comments.

## Layer 2b · GPU bindings and shader registration

Declare the package dependency with `allow_ffi: true`. Provide
`sgl.gpu.Driver` when creating resources or validating game code.
`BindingTier.of(device)` selects Extended at 48 sampled textures per
stage. `BindLayouts.new(device)` owns the selected tier’s frame, scene,
material, blended and caster layouts. Use `for_material(modifiers)` to
select the plain, wet or detail layout. Detail and wet detail share a
layout. `MAP_BINDINGS` preserves the 19-map order used by material records.

`Samplers.new(device)` creates the shared shadow, environment, linear,
trilinear and nearest samplers. Release both owners exactly once with
`Samplers.release(move samplers)` and `BindLayouts.release(move layouts)`.
Standalone layout constructors and `Sampler.key(anisotropy).create(device)`
return handles the caller releases separately.

Validate before passing game WGSL to a program builder. For example, in a
function with `needs { sgl.gpu.Driver } fails { ShaderError }`:

```blood
let checked = validate_material_shader(source, layouts.tier, [.Texture2D])
let program = geometry_program(.Instance, .Plain, layouts.tier,
    .Game(checked.source.clone()), false, Modifiers {})
```

- Material and glow take source, tier and ordered input kinds. HDR effects
  take source and input kinds. Use `[]` for no inputs. Sky, emission and
  displacement take source alone. The other functions are
  `validate_glow_shader`, `validate_hdr_effect`, `validate_sky_layer`,
  `validate_emission` and `validate_displacement`.
- Write `shader_input_N` for fragment reads and `shader_vertex_N` for
  material vertex reads. Kinds are Texture2D, Texture2DArray, Texture3D,
  Buffer and Ocean. A vertex read reserves a second binding for previous
  data. The validator rejects game-declared bindings.
- Use the returned `ValidatedShader.source` for composition. It includes
  generated resource accessors and any entry wrappers. The renderer calls
  `glow_fragment`, `ray_emission` and `material_vertex` for displacement.
  Registration also accepts `glow_surface`, `emission_surface` and
  `displace_vertex` with the same signatures.
- The result includes parameter size, alignment, ordered fields and byte
  offsets, input bindings, stage visibility and the coat, volume, time,
  vertex-time and sun flags. Failures use the typed `ShaderError` cases.
  [Naga 30](../../tools/wgsl/README.md) checks the isolated contract and
  every composed program selected for the tier.

The [GPU bridge](../gpu/driver.h) supports 3D uploads, explicit views,
per-axis sampling, ranged bindings, copies and indirect draws.
`VertexLayout.append_attributes` emits a slot for `pipeline_3d`. Render
and compute pipelines accept zero to four layouts. `begin_render_3d`
accepts up to eight colors, optional resolves, independent depth and
stencil operations, and timestamps. A depth-only pass has empty color
slices. Supply 0.0 for reverse-Z depth clear.

## Retained scene registries (Layer 3a)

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
let models = Models {gpu}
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

- Pass the device and queue as `UploadContext`. Create `Textures.new(gpu)`
  inside `MaterialSources`. Add images in asset order and give `Materials.add`
  their IDs alongside the authored maps and `SurfaceMaterial` values.
  For KTX2 use `Image.Compressed(CompressedImage.from_ktx2(bytes)?)`.
  BC7 uses two views. ETC2 and ASTC colour sampling uses the decoded
  companion when the driver only exposes a linear compressed format.
- `MaterialSources` also owns `RenderTextures` and `Shaders`. Register
  buffers and textures with `ShaderResources` and pass the returned
  handles’ `.id` values in shader input order. Material, glow, sky and HDR
  registration use the Layer 2b validators. Read parameter sizes and field
  offsets from `get_view(id)?.validated.layout`.
- `Instances.prepare_frame(mut models,materials,gpu)` uploads dirty geometry,
  object and shader records, draw candidates, sets, chains and skinning
  dispatches. Scene source offsets are in u32 words. The separate shadow
  position and index ranges are in elements. Run the deform stage before
  drawing. Bind the current buffers with `Objects.bind` or pass
  `Objects.buffers` to `Shaders.bind` for custom inputs.
- Call `Materials.prepare_frame` for each drawn material and
  `Shaders.prepare_frame(id,mut resources)` for each drawn surface shader.
  After submission,
  call `Instances.finish_frame()`, `Materials.finish_frame(queue)`,
  `RenderTextures.finish_frame()` and `Shaders.finish` for submitted material
  shaders. On a discarded attempt skip those calls, release snapshots with
  `Materials.discard_frame()` and `Shaders.discard_frame(mut resources)`,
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

## Scene and world content (Layer 3b)

`Scene.new(gpu, options)` creates a linear owner for the layouts, samplers,
lookup tables, registries and GPU allocations. The caller keeps the device
and queue. `SceneOptions.ray_data` defaults to `.Enabled` and must match
prepared models. See Layer 3c for ray preparation and compute work.

```blood
let scene = Scene.new(UploadContext {device,queue},SceneOptions {})?
errdefer Scene.release(move scene)
let ids = scene.add_asset(asset)?
let instance = scene.add_instance(InstanceState.new(ids.model),.Static)?
let light = scene.add_light(Light.default())?
let attempt = scene.begin_frame()
scene.prepare_view(camera,[width,height])?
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
  `prepare_frame()` uses an identity view and a one-pixel viewport.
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

## Portable scene rays (Layer 3c)

The portable WGSL walker uses the same two buffers on native GPUs and
WebGPU. The source starts with the visibility mask and static and moving
roots. It holds level-zero texture data, material and section records,
indices and packed vertices. The second buffer holds inverse transforms,
model BVHs and both instance BVHs. The model builder uses 16-bin surface
area splits. Each four-way node has outward-rounded bounds and leaves
hold at most four triangles or instance indices. Instance rays preserve
world distance through nonuniform scale.

Set `SceneOptions.ray_data` and `PreparedModelOptions.ray_data` to
`.Disabled` together to omit ray images, ray records and BVHs. Raster
pulling still uses the shared geometry buffer. Hardware BLAS and TLAS
support is tracked in [issue #7](https://github.com/stevepryde/sgl-blood/issues/7).

- Set `set_ray_visibility_mask` before preparation. Group zero is always
  visible. Opaque and masked rigid meshes participate when capture is
  enabled. A blended mesh needs a ray alpha cutoff. Transmission and
  skinned or morphed instances stay outside the portable walk.
- For a single rigid mesh, call `PreparedModel.with_ray_displacement`
  before adding it. Use `set_instance_ray_positions` for model-space
  positions in vertex order, or `use_material_ray_displacement` for a
  bounded material vertex shader without external inputs. Pass `.None`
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

## Views and draw lists (Layer 4a)

Keep one `ViewHistory` and one `FrameViews` per camera. After
`Scene.prepare_view`, resolve `EffectiveConfig.for_scene` and call
`FrameContext.prepare` with the render and output sizes, render origin,
jitter and teleport distance. A nonpositive distance disables automatic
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
- `view_clusters` supports camera tile candidates, one culled list,
  cubic world cells and logarithmic frustum slices. For the sliced path,
  pass `frustum_cluster_module()` to `compose_with`. The grid precedes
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
  Draw each cascade’s `indexed` runs alongside its GPU list. Use
  `IndirectRuns` for CPU-selected indexed or scatter draws. For
  statistics, `encode_copy` records a staging copy and `finish` accepts
  the host-mapped bytes after submission. The driver has no mapping API.

Call `release` on `FrameViews` and separately owned lists, sky bindings and
readback buffers. The scene owns the material groups and placement buffers.

## View resources and pipelines (Layer 4b)

Keep each resource owner on one device. Handles returned by a cache belong
to that cache. Record their use before replacing or releasing them.

- Resolve render, scene and output extents with `ViewSizes.resolve`, passing
  whether FSR is running. Call `ViewTargets.resize` with those sizes and
  `TargetOptions` before recording. Only changed attachments are replaced.
  An allocation failure leaves the previous set usable. Set `masks` when
  drawing temporal masks and `keep_masks` to hold them between uses.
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
  compiles misses. Call `retain` after shader removal or specialization
  changes to discard stale revisions and keep the two latest feature sets.
  A `CompilePlan` warms the same cache. Each `step` spends its budget
  on misses and leaves a failed slot pending for retry.
- `PostFx.prepare` supplies camera jitter. Pass the resulting history to
  `begin` with the planar coverage view when running Crystal SSR. The
  compute pass packs receiver and opaque lobes for `sgl.post_fx`.
  Resolve reflections and TAA, then call `settle` with the submission
  outcome. `MotionTiles.encode` writes tile and neighbourhood maxima into
  the open compute pass. Call `ComputeGroups.finish` before reusing the
  encoder.
- `TracePaths` composes a stage with the portable BVH provider and caches
  ordinary and observed entries. For diagnostics, call `RayObservation.begin`
  once per frame, `prepare` before tracing and `reduce` after the trace pass.
  Use `copy_totals` to stage the counters and `RayWork.read` on the bytes
  mapped by the host. Hardware ray queries remain optional under issue #7.

Use `forget_inputs` to drop cached references when retiring view inputs.
Call each owner's `release` when done. Compile plans own no GPU resources.

## Geometry and lighting stages (Layer 5a)

Create one set of stages per view. The caller owns the encoder, scene,
`FrameViews`, `ViewTargets`, `ViewBindings` and `GeometryPipelines`. Each
stage owns its compute pipelines, cached groups and intermediate targets.
Pass output views or buffers to the next operation through the frame
bindings. No stage calls another stage.

- Begin the scene frame and resolve `EffectiveConfig`. If using voxel GI,
  pass the uniform from `DynamicGiStage.placement` to `FrameContext.prepare`.
  `PrepareStage.frame` sets ray time, visibility and consumers, prepares
  the scene, dispatches particle emission and simulation, and fills
  `FrameViews`. Use `PrepareStage.encode` alone for scene preparation
  without the view lists. Each path prepares the scene once.
- `DeformStage.encode` applies skin and morph work to the geometry pool.
  `MipChainsStage.encode` downsamples matching textures in groups of four
  or singly. Use `refresh` for procedural emission alone. The broader
  `Scene.encode_ray_updates` already includes that refresh.
- `CullStage.encode` writes indirect draws for instances, sections and
  scatter. Cull each cascade before rendering it. For camera occlusion,
  draw early depth, call `build_depth` to reduce reverse-Z depth into
  Hi-Z, then cull and draw the late list. `LightCullingStage.encode`
  refines the camera cluster lists with tile depth or a sky fallback.
- `ShadowsStage.encode` draws directional cascades with indirect and
  indexed casters. `local` packs equally sized faces, caches static
  depth, then copies it before adding moving casters. Bind `atlas` for
  the camera and `static_atlas` for captures. `contact` takes a projected
  light and a short, medium or long reach. For portable ray shadows,
  pass the shadowed sun index and eligible local light IDs in priority
  order to `assign`. Pass its table to `traced` for tracing, tile
  classification, temporal filtering and full-resolution upsampling.
- `OpaqueStage.encode` records reverse-Z depth, G-buffer, lighting or
  fused MRT passes. Request `.Depth` for each culling phase and `.Fused`
  once for lighting. When the device attachment budget requires a split,
  these calls draw the G-buffer (with a separate anisotropy pass if needed)
  and lighting respectively. Lighting and fused passes draw the backdrop.
  `ambient_occlusion` returns the packed visibility and bent normal view
  after depth reduction, [XeGTAO](LICENSE-xegtao.txt) and temporal
  denoising. `project_water` returns the receiving material when caustics
  are active. Use `lighting` to bind masks and the optional water volume.
- `SkyStage.encode` updates Bruneton transmittance, multiscattering and
  sky-view tables as inputs change, projects aerial perspective, and
  captures and filters the six sky faces into the environment atlas.
  Upload a custom layer once through `SkyBindings` and share its bindings
  between capture and backdrop. Use `map_axes` for an environment map.
  Call `copy_axes` before diffuse lighting reads the frame uniform.
- `ProbePrefilterStage.encode` builds the source mip chain for a completed
  cube capture and filters seven roughness levels with GGX. `copy_to`
  takes the destination cube index and array capacity in cubes. It writes
  all six faces of each level to the array.
- `DynamicGiStage.encode` rebuilds newly exposed or edited clipmap bricks,
  culls sections, voxelizes triangles and resolves directional surfaces.
  It injects direct light and filters the radiance atlas, with propagation
  above Low quality. Use `atlas()` as the cone tracing input.

Call `settle` on stages and view history with the submission outcome.
`PrepareStage.settle(mut scene, finished)` finishes or discards the scene
attempt. A failed attempt leaves the previous particle state, temporal
history and GI atlas available for retry. Release each owner when done.

The Layer 5a shaders embed 44 upstream WGSL sources.
The composer resolves their dependencies, precision and portable trace
providers. The stage tests use `sgl.gpu_mock` to inspect recorded commands,
resource bindings, retries, allocation failures and handle lifetimes.

## Ray producers and reflections (Layer 5b)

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
   context. Crystal uses that context. Velvet builds its own depth pyramid
   and filtered history. Planar pictures overlay the result in place.
   World reflections need a source-ID attachment and the `ray_lit` group.
   They classify tiles, trace the portable BVH and denoise the hits before
   opaque composition. With `observe`, copy the stage's `observation`
   totals after resolving. The returned view feeds transparent receivers.
4. Call `settle(submitted)` on the stage, post effects and view history.
   Velvet and World keep the last submitted history on discard. Crystal
   resets accumulation and clears any overlaid result on retry. Use
   `forget_inputs` when retiring bindings and `release` when done.

Of the 22 upstream reflection WGSL files, `shaders/stage_reflections.blood`
embeds 19 and `shaders/lighting.blood` already supplies the three source
completion modules. Hardware ray queries remain tracked in issue #7.

## Water, ocean, fog and transparency (Layer 5b)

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

The 16 embedded WGSL files include separate simulation and waterline
grids. See `LICENSE-webgl-water.txt` for the waterline shader attribution.

## Camera effects, presentation and capture (Layer 5c)

Keep these stages per view. Each encode returns a borrowed target for the
next consumer. Settle each attempted stage and the view history with the
same submission result. On failure, discard the encoder and call
`settle(false)` before retrying. This preserves the last submitted temporal
images, exposure and sample count. Release the stages when retiring the
view. The linear owner `AntialiasingStage.release(move aa)` releases its
TAA context or FidelityFX upscaler and shared resources.

- Include `aa.fsr_available()` in the device FSR capability before resolving
  settings. Resolve `ViewSizes` with `effective.fsr`. Preview history with
  `ViewHistory.begin(input, Jitter {}, origin, teleport)`. Pass that frame
  and `effective.temporal_mode()` to `AntialiasingStage.prepare`. Use
  `aa.render_size()` for target allocation. Creation failure selects scene-sized
  TAA immediately. Dispatch failure returns the composite and disables FSR
  for later frames. Supply
  its jitter to `FrameContext.prepare` with the same origin and teleport
  distance. For TAA, call `responsive` with the prepared frame uniform and
  the view's rigid motion flag. Pass the result to `encode`. Off and SMAA
  pass the composite through unchanged.
- Call `ExposureStage.prepare_fixed(gpu, exposure)` before transparency and
  bind the returned view. Automatic exposure uses the last submitted value
  (initially 1.0). Call `encode` on the HDR composite with the same settings
  and pass the returned multiplier to FSR, HDR effects and post processing.
  Durations are in milliseconds.
- Prepare `HdrEffectStage` with the scene and the frame's effect during
  scene preparation. It retains its own bindings and parameter snapshot
  through registration changes. Encode it with the camera and primary sun.
  `DepthOfFieldStage` takes the lens and depth. `MotionBlurStage` reduces
  motion into tiles and skips frames without valid history.
- Use `Presentation.resolve` with the completed AA mode and capture flag.
  Set `compact` only if RG11B10 float render attachments are available.
  `PostStage.encode` combines bloom, local exposure and tone mapping,
  then applies SMAA, FSR1 upscaling and sharpening as selected. SMAA
  uploads the embedded PNG tables on first use and masks weights with
  Stencil8. See `LICENSE-smaa.txt`, `LICENSE-three.txt` and
  `LICENSE-khronos-tone-mapping.txt` for attribution.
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

## Checks

Run from the workspace root.

```sh
blood check
blood lint sgl.r3d
BLOOD_NO_VERDICT_CACHE=1 blood test sgl.r3d
```
