# Custom WGSL validation

Velox checks game styles at renderer construction, before pipeline creation.
This small Rust library exposes the original Naga parser, type checker and
SGL counted-loop analysis through C entry points. Blood owns shader assembly
and rendering. The GPU backend compiles the resulting WGSL.

## Direct native backends

Metal, Vulkan and Direct3D 12 build this library with Cargo by default.
To build Blood apps without installing Rust on the consumer machine,
supply a static library built from the same SGL revision for the same OS,
CPU and ABI. The executable still links Rust and Naga for shader validation
and translation. Replace the archive when you update SGL.

Build once from the repository root on a matching machine with Rust installed.

```sh
cargo build --manifest-path tools/wgsl/Cargo.toml --target-dir out/cargo --release --locked
```

Copy `out/cargo/release/libsgl_wgsl.a` to the consumer machine. Set
`SGL_WGSL_LIB` to its absolute path before using [sgl-cc](../../scripts/sgl-cc),
the direct backend build scripts, or [scripts/build](../../scripts/build)
with Metal.

```sh
export SGL_WGSL_LIB="$PWD/.local/libsgl_wgsl.a"
BLOOD_CC="$PWD/scripts/sgl-cc" blood build host_smoke.main --release -o out/host_smoke
```

For Windows x64, add `--target x86_64-pc-windows-msvc` to the Cargo command.
Copy `out/cargo/x86_64-pc-windows-msvc/release/sgl_wgsl.lib` and set
`$env:SGL_WGSL_LIB` to its absolute path before running
[`tools/d3d12/build.ps1`](../d3d12/build.ps1). For MinGW, use
`--target x86_64-pc-windows-gnu` and the resulting `libsgl_wgsl.a`.

Unset `SGL_WGSL_LIB` to resume automatic builds. The optional Rust
`wgpu` backend builds its own copy with Cargo.

## Browser

Install the `wasm32-unknown-unknown` target and build the Wasm module.

```sh
export CARGO_TARGET_DIR="$PWD/out/cargo"
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked --target wasm32-unknown-unknown
```

`await validator(url, getMemory)` in [web.mjs](web.mjs) returns the
`sgl_validate` import. Supply the URL of
`out/cargo/wasm32-unknown-unknown/release/sgl_wgsl.wasm` and a callback
returning Blood's current `WebAssembly.Memory`.

## Velox

```c
uint32_t sgl_validate(const uint8_t *wgsl, size_t len, uint32_t style_start);
```

Pass the complete UTF-8 module and byte offset of the game style. The buffer
must remain readable for the duration of the call. Zero means success, 1
indicates invalid WGSL or forbidden declarations, and 2 indicates a loop whose
bound cannot be proven or whose total work exceeds 256 iterations per call.

[loops.rs](src/loops.rs) comes from SGL's
[sgl-wgsl](https://github.com/stevepryde/sgl/blob/6f14b9301ede38def0a5233f28783d2a8f09f22a/crates/sgl-wgsl/src/lib.rs).
[lib.rs](src/lib.rs) adapts the same revision's
[Velox validation](https://github.com/stevepryde/sgl/blob/6f14b9301ede38def0a5233f28783d2a8f09f22a/crates/sgl-velox/src/shader.rs)
and also rejects empty entry points. Copyright 2026 Stephen Pryde.
See the repository's [dual license](../../LICENSE).

## SGL3D

The [Blood wrapper](../../pkg/r3d/shading_validate.blood) supplies
`sgl_r3d_validate` with trusted contract and program templates, separate
game source and input kinds. On native hosts link the same static library.
For browsers, pass the instantiated validator’s exports as the second
argument to `webGPU(getMemory, instance.exports)`. The bridge copies
the byte slices to the validator’s memory and returns the result to Blood.
The original Velox `validator` import remains available.

[driver.h](../../pkg/gpu/driver.h) declares the ABI. The kinds 0–5 are
material, glow, sky layer, HDR effect, emission and displacement. Tier 0
is Basic and 1 is Extended. The prefix and source are UTF-8, each limited
to 1 MiB. The program buffer (up to 32 MiB) uses
`\n// SGL next program\n` as separator and `// SGL game module here`
as insertion point. A template beginning with `// SGL names only\n`
reserves declarations from another provider. Input bytes 1–5 denote
2D texture, 2D array, 3D texture, storage buffer and ocean respectively.
Up to 64 inputs are accepted before checking per-stage budgets.

The return value is the required output size in bytes, or zero for a bad
ABI request. A short output slice is left untouched. A complete result
starts with a little-endian u32 status. Zero precedes metadata, any other
status identifies a typed error. Strings carry a u32 byte count followed
by UTF-8. The [encoder](src/r3d/mod.rs) and Blood decoder define the
field order. The validator adapts SGL’s `sgl-3d/src/shading/shader`
and `content/shader.rs` under the repository’s dual license.

To bound parser stack usage, both `sgl_validate` and `sgl_wgsl_diagnose` reject
nesting over 128 levels or more than 256 operator symbols between statement
or block boundaries. Comments are ignored. The standalone diagnostic points
to the first symbol over the limit.

## Standalone diagnostics

`sgl_wgsl_diagnose(wgsl, len, out, out_cap)` checks UTF-8 WGSL with Naga's
default capabilities and no SGL style restrictions. It returns zero on success.
On failure it writes a UTF-8 prefix of `line\tcolumn\tmessage` (1-based, no
NUL) and returns the full byte count. Retry with that capacity if truncated.
Null output or zero capacity returns 1 on failure.
