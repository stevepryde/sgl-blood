# Shipping licence notices

SGL's first-party code is available under [MIT](../LICENSE-MIT) or
[Apache-2.0](../LICENSE-APACHE). Third-party code and assets keep their own
terms. The [source notices](../THIRD_PARTY_NOTICES.txt) cover material
included in this repository. The [distribution snapshot](../DISTRIBUTION_NOTICES.txt)
covers the library workspace with WebAssembly runtime notices. It excludes
test dependencies, examples, native SDKs and game assets.

## Generate a game's notices

Use Python 3.9+ and the same Blood installation, lockfile and package selection
as the release build. For Git dependencies, point `SGL_BLOOD` at a clean
SGL checkout at the game's locked revision. Run from the game root after
`blood pkg fetch`. Use the **package name** from `package.blood`, without
the entry function.

```sh
python3 "$SGL_BLOOD/scripts/distribution_notices.py" out/NOTICES.txt \
  --package my_game --target web
```

Repeat `--package` for additional packages shipped together. The generator
follows `deps` through `blood pkg info --frozen --json`, excluding test edges.
It records package versions, Git revisions and known credits. It works at
package granularity, so it can retain notices for functions the linker removes.
Recreate the file whenever the selected code, tools or assets change.

| Target | What to include |
| --- | --- |
| `native` | CPU-only native program, such as a server or an asset tool. |
| `web` | Wasm runtime and the selected packages' shader notices. Serve [only their shader groups](../pkg/gpu/README.md#browser-shader-packs). |
| `metal` | The native shader archive. Add `--slang-root PATH` if shipping Slang for runtime compilation. |
| `vulkan` | The native shader archive and Slang compiler. |
| `d3d12` | The native shader archive, Slang, statically linked SPIRV-Cross and the matching DXC notices. |

Native SGL hosts embed one archive with all renderers' shaders. The generator
includes those shader credits even for a game that uses just one renderer.
For Vulkan and D3D12 it reads the complete [Slang SDK](getting-started.md#2-slang-shaders)
from `--slang-root`, `SGL_SLANG_ROOT` or the SGL checkout's `.local/slang`.
Extract the SDK for the **target platform**, including `LICENSE`, `LICENSES/`
and `third-party-notices/`. The Windows build has an extra mimalloc notice.

### Windows

The [Windows launcher](../scripts/game_build.ps1) copies `slang-compiler.dll`,
`dxcompiler.dll` and `dxil.dll`. Supply the applicable redistribution documents
from the **same Windows SDK** as the two DXC DLLs. Use one combined UTF-8 file
or repeat `--dxc-notice` for separate files.

```powershell
python "$env:SGL_BLOOD\scripts\distribution_notices.py" out\NOTICES.txt `
  --package my_game --target d3d12 --dxc-notice licenses\windows-sdk-dxc.txt
```

If shipping binaries from a [standalone Microsoft DXC release](https://github.com/microsoft/DirectXShaderCompiler/releases)
instead, pass its extracted directory to `--dxc-notice`. The generator reads
`LICENCE-MIT.txt`, `LICENSE-LLVM.txt` and `LICENSE-MS.txt` from that directory.
Check the terms for the exact binaries you distribute. Collecting notices
does not establish redistribution rights or satisfy separate end-user terms.

### Game content and other dependencies

- Use `--package-notice name=FILE` for each external dependency outside the
  supported SGL and Blood packages. Supply its original licence, copyright and
  bundled notices. Repeat the option as needed. Unresolved external packages
  stop generation before the output is replaced.
- Game workspace code is treated as game-owned. Add `--notice FILE` for other
  material you ship, including copied code, fonts, music, artwork, JavaScript,
  custom shaders or additional native libraries. Keep the originals separate
  from the generated file. Review any bundled FFmpeg build separately from
  the [capture package](../pkg/capture/README.md) that invokes it.
- For derived motion, include the motion compiler's [attribution and provenance
  files](../scripts/motion_compiler/README.md#rights-and-distribution). Check
  the terms of any separately supplied example assets.
- Put the notices in the final installer, archive or app bundle. Link to the
  file from a browser release. Open the packaged copy or published link to
  confirm that players can read it. The build command does not package notices.

## Maintaining the repository

Keep original notices beside adapted code. Record the upstream revision,
source and affected packages in [upstreams.json](../licenses/upstreams.json).
Retain notices for older revisions while their code remains in use. Include
`@shaders` in the package list for code compiled into the shared native pack.
Use an empty list for source-only fixtures. For a downloaded licence, put
any local provenance above a line reading `Upstream notice:` with a blank
line on either side. Refresh preserves this header. An `until` marker ends
the excerpt in generated notices without changing the local original. Review
`manual` entries against their recorded sources when updating a port.

```sh
# Rebuild the source aggregate from local files, or compare it without writing.
python3 scripts/source_notices.py generate
python3 scripts/source_notices.py check

# When updating pinned source licences, fetch the recorded originals.
python3 scripts/source_notices.py refresh

# Regenerate the SDK-independent workspace snapshot.
python3 scripts/distribution_notices.py DISTRIBUTION_NOTICES.txt --workspace --target web
```

On a toolchain upgrade, review the release's `THIRD-PARTY-NOTICES.md`,
`UNICODE-LICENSE.txt`, and package revisions against
[runtime_notices.py](../scripts/runtime_notices.py). Include inherited standard
library code and target-specific runtime components. Keep compiler-only tools,
benchmarks, unrelated packages and test fixtures out of game bundles. When
upgrading SPIRV-Cross, update the [retained notices](../licenses/native/SPIRV-Cross.txt)
from the sources and headers compiled by the [D3D12 backend](../tools/d3d12/build.ps1).
