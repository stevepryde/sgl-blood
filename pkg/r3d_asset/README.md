# sgl.r3d.asset

Add `Dep { name: "sgl.r3d.asset" }` to import scenes and textures on the CPU.
The package uses pure Blood, `caps: []` and no FFI. It can run independently
of the renderer. See the [import contract](../../specs/r3d.md#asset-import).

## Loading a scene

```blood
fn read_model(bytes: [u8]) -> sgl.r3d.asset.Asset fails { sgl.r3d.asset.Error } {
    let limits = sgl.r3d.asset.LoadBudget.new(67108864, 268435456)?
    sgl.r3d.asset.load_slice_with_options(bytes, sgl.r3d.asset.LoadOptions { budget: limits })?
}
```

- `load_slice` reads GLB or glTF JSON with embedded buffers and images.
  Use [`sgl.r3d.fs`](../r3d_fs/README.md) for files on disk.
- `LoadBudget` tracks source bytes and decoded bytes separately. Each cap
  defaults to 4 GiB natively and 1 GiB on WebAssembly. These limits cover
  inputs and decoded content. Temporary decoder storage and allocator
  capacity can increase peak memory. Image sides are limited to 16,384.
- `LoadOptions.images` replaces images by document index. An absent entry
  or `.Decode` uses the authored image. `nodes` optionally selects mesh
  nodes by name. For dynamic selection, `load_adapted_with_reader` and
  `load_slice_adapted` accept inline callbacks for image sources and mesh
  inclusion. Blood closures must be passed at the call site. Unused images
  retain their indices and appear in `Asset.ignored`.
- The default scene, or the first scene, supplies the mesh and light
  placements. Rigid geometry is baked into world space, including reflected
  winding. Skinned vertices stay in bind space. Compatible primitives batch
  by material, skin use, morph bindings and UV span. Instanced meshes stay
  local with a world transform per placement. Use `sgl.r3d.place_light` in a rendering host
  to combine each light definition with its placement transform.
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

## External resources

Use `load_with_reader(bytes, options, read)` for an archive or a virtual
filesystem. The inline reader receives a raw external URI and a byte limit.
Return `Result<Vec<u8>, sgl.r3d.asset.Error>`. Apply your own URI policy
before accessing storage and enforce the limit before allocating. Data URIs
and embedded chunks are handled internally. The importer charges the actual
response size and requires buffers to match their declared length.

```blood
let asset = sgl.r3d.asset.load_with_reader(bytes, options, { uri, limit =>
    if uri != "mesh.bin" { .Err(.InvalidSource) }
    else if mesh.len() > limit { .Err(.SourceBudget) }
    else { .Ok(mesh.clone()) }
})?
```

Use `load_adapted_with_reader(bytes, options, choose_image, include_node, read)`
to combine this with dynamic image replacement and node selection.

## Images and mesh compression

`Image.decode(bytes, limits)` reads PNG, JPEG or KTX2. `Rgba8MipChain.new` builds separate
linear-light colour and raw data chains using area weighting, with linear
alpha in both. `Rgba8MipChain.fit(src, srgb, max_side)` returns just the first
level that fits a positive side limit, filtering only the requested chain.
`CompressedImage.from_ktx2` validates block-aligned BC7,
ETC2 RGBA8 and ASTC 4×4 chains, including Zstandard storage.
`decode_level_0` decodes BC7 or returns a supplied ETC2/ASTC companion.
Meshopt vertex, triangle and sequence streams and attribute filters support
both EXT and KHR compressed views. See [the meshoptimizer notice](../r3d/LICENSE-meshoptimizer.txt).

## Character rigs

`Asset.rig` is an [`sgl.anim.Rig`](../anim/README.md). Add a direct
`sgl.anim` dependency when sampling its clips or solving springs.

`VRMC_springBone` 1.0 imports into `asset.rig.springs`, including unskinned
joints, centers, collider groups, spheres and capsules. The extended collider
extension supports shape overrides and planes. Optional unsupported versions
are reported once in `Asset.ignored`. Optional inside colliders retain their
base shape. Required unsupported versions or inside colliders fail to load.

Run `blood test sgl.r3d.asset` for the standalone importer suite.
