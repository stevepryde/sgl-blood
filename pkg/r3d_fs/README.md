# sgl.r3d.fs

Add `.Fs` to the host's capabilities and
`Dep { name: "sgl.r3d.fs", caps: [.Fs] }` to its dependencies. These
functions need `std.sys.Fs` and return [CPU assets](../r3d_asset/README.md).
They require no renderer or FFI.

- `sgl.r3d.fs.load(path)?` reads a GLB or glTF scene.
- `load_with_options(path, options)` applies import limits and selection.
- `load_adapted(path, options, choose_image, include_node)` accepts inline callbacks.
- `load_image(path, limits)` reads a PNG, JPEG or KTX2 file.

Declare `sgl.r3d.asset` directly to construct `LoadBudget` or `LoadOptions`.
The loader uses the same source and decoded budgets as byte import.

## External files

All scene loaders resolve relative files under the document directory.
They reject parent segments, schemes and symlink components in external
references. The loader checks each component with
`lstat`, checks the resolved path against the canonical directory, then
opens the final file with `read_regular_bounded_nofollow`. Blood 0.0.30
lacks descriptor-relative `openat` traversal in `std.sys.Fs`. A concurrent
writer can swap a parent directory for a symlink between the checks and
open ([#6](https://github.com/stevepryde/sgl-blood/issues/6)).
Use a directory protected against concurrent changes or load self-contained
bytes with `sgl.r3d.asset.load_slice`.

Run `blood test sgl.r3d.fs` for filesystem cases.
