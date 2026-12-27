# wgsl

Add `Dep { name: "wgsl" }` for headless shader checks in native or Wasm
Blood programs. The package requires no capabilities, GPU, FFI or dependencies.

`wgsl.validate(source)` returns an empty vector on success or the first
`Diagnostic` with 1-based `line`, `column` (UTF-8 byte column) and `message`.
Use `wgsl.check(source)?` to propagate the same diagnostic directly.

The checker tokenizes nested comments and numeric literals, collects function
signatures before checking bodies, and checks declarations, stage outputs,
scopes, calls, operators and control flow. It follows the asset checker’s
conventions of requiring a function, accepting module-level `let`, and allowing
`discard` only directly in a fragment entry point. Comments are opaque to WGSL.
Parse application-specific metadata separately. Single-component vector member
writes (`v.x = 1.`) are allowed while multi-component swizzle writes (`v.xy = ...`)
are rejected by this checker.

This is an early check for shader assets. It uses ASCII identifiers, bounds
nesting at 96, and does not fully resolve resource intrinsics, constant
expressions, layout or uniformity. Use WebGPU shader compilation and pipeline creation
for backend validation. This standalone package is independent of SGL’s
[Slang game shaders](../../docs/r3d-examples.md#author-a-game-shader). Validation allocates temporary parser state
and belongs on the load or reload path.

The parser adapts the MIT OR Apache-2.0 Mycelium Blood asset checker
(`pkg/dev/src/wgsl.blood`).
