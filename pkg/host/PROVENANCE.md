# Provenance

`sgl.host` provides AppKit, X11 and Win32 window bridges. The native
implementations of the `sgl_*` and `sgl_host_*` C ABI are
[Metal 3 and MetalFX](../../tools/metal/) on macOS,
[Vulkan 1.3](../../tools/vulkan/) on Linux and Windows, and
[Direct3D 12](../../tools/d3d12/) on Windows.

Direct3D 12 links [SPIRV-Cross](../../licenses/native/SPIRV-Cross.txt)
and uses DXC. The native backends can load the Slang compiler.
See [shipping notices](../../docs/licensing.md) for runtime distribution.
