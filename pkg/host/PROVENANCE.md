# Provenance

`sgl.host` provides a pure macOS AppKit/Metal window bridge (`window_macos.m`)
and links against the workspace Rust static library [`tools/wgpu`](../../tools/wgpu/)
(`libsgl_wgpu.a`), which wraps `wgpu` 30 (`gfx-rs/wgpu`, dual-licensed MIT OR
Apache-2.0) and `objc2-metal` / `objc2-metal-fx` (MIT) to expose the `sgl_*`
and `sgl_host_*` C ABI.

No vendored WebGPU C headers are required inside `pkg/host/`. See
[`tools/wgpu/README.md`](../../tools/wgpu/README.md) for the note on switching
back to `wgpu-native` once upstream C bindings expose full hardware ray tracing,
bindless texture arrays, and subgroups.
