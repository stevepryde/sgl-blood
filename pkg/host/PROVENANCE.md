# Provenance

`sgl.host` provides a pure macOS AppKit/Metal window bridge (`window_macos.m`)
and links via `scripts/sgl-cc` against either:

- [`tools/metal`](../../tools/metal/) (`libsgl_metal.a` + `libsgl_wgsl.a`,
  default on macOS) — direct Objective-C Metal 3 + MetalFX + Slang/WGSL shader
  bridge implementing the `sgl_*` and `sgl_host_*` C ABI; or
- [`tools/wgpu`](../../tools/wgpu/) (`libsgl_wgpu.a`, used on non-macOS or when
  `SGL_BACKEND=wgpu` is set on macOS) — wraps `wgpu` 30 (`gfx-rs/wgpu`,
  dual-licensed MIT OR Apache-2.0) and `objc2-metal` / `objc2-metal-fx` (MIT)
  behind the same `sgl_*` and `sgl_host_*` C ABI.
