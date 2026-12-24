# Custom WGSL validation

Velox checks game styles at renderer construction, before pipeline creation.
This small Rust library exposes the original Naga parser, type checker and
SGL counted-loop analysis through one C function. Blood owns shader assembly
and rendering. The GPU backend compiles the resulting WGSL.

Build from the repository root with Rust, Cargo and the
`wasm32-unknown-unknown` target installed.

```sh
export CARGO_TARGET_DIR="$PWD/out/cargo"
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked --target wasm32-unknown-unknown
```

Link `out/cargo/release/libsgl_wgsl.a` on native hosts. On the web,
`await validator(url, getMemory)` in [web.mjs](web.mjs) returns the
`sgl_validate` import. Supply the URL of
`out/cargo/wasm32-unknown-unknown/release/sgl_wgsl.wasm` and a callback
returning Blood's current `WebAssembly.Memory`.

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
