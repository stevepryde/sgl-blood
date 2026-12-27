# Provenance

`sgl.host` provides AppKit, X11 and Win32 window bridges. The native
implementations of the `sgl_*` and `sgl_host_*` C ABI are
[Metal 3 and MetalFX](../../tools/metal/) on macOS,
[Vulkan 1.3](../../tools/vulkan/) on Linux and Windows, and
[Direct3D 12](../../tools/d3d12/) on Windows.

The former Rust backend wrapped `wgpu` 30 (`gfx-rs/wgpu`, dual-licensed
MIT OR Apache-2.0) and `objc2-metal` / `objc2-metal-fx` (MIT).
