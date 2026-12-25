# sgl.r3d

Milestone 10A implements the CPU content layer in pure Blood. The package has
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

`Asset.rig` retains rest transforms, inverse binds, morph weights and raw
animation channels. Milestone 10B adds playback, IK, spring bones and motion
matching. Milestones 10C–10G add shading, scene management, views, stages
and rendering.

Run from the workspace root.

```sh
blood check
blood lint sgl.r3d
BLOOD_NO_VERDICT_CACHE=1 blood test sgl.r3d
```
