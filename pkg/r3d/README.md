# sgl.r3d

The CPU content and animation layers use pure Blood. The package has
no FFI or GPU dependency. File entry points use `std.sys.Fs`. Applications
that already have bytes can import assets without providing a filesystem.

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
  open (TOCTOU). Use a directory protected against concurrent changes or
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
infinite reversed-Z projection. Scene descriptions and typed IDs are data
for the later scene layer.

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
The solver adapts [Godot Engine code](LICENSE-godot.txt). Motion matching
belongs to Milestone 10B-2.

Run from the workspace root.

```sh
blood check
blood lint sgl.r3d
BLOOD_NO_VERDICT_CACHE=1 blood test sgl.r3d
```
