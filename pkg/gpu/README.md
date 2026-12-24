# sgl.gpu

[Driver](driver.blood) is the host interface used by the Blood renderer.
The package adapts texture formats and usage flags from Anomaly Blood's
[GPU package](https://github.com/anomalyco/blood/tree/v0.0.22/pkg/gpu)
under its [MIT licence](LICENSE-Blood). The hardware service is new.
It contains only operations needed by Velox. It does not ship the upstream
simulator or require an Anomaly checkout.

The game supplies trusted, live host handles as opaque u64s. Do not construct
handles from data, mix devices, reuse a released handle or pass a different
object type. Native handles cross a C FFI boundary and invalid pointers can
crash the process. Zero denotes an absent optional object. Layout and
descriptor encodings are documented in [driver.h](driver.h). For custom
adapters, `sgl_write` takes a byte count and `sgl_rows` takes a count of
16-byte rows, each containing four little-endian f32 values.

- Native hosts link [native.c](native.c), wgpu-native and the [validator](../../tools/wgsl/).
  Cast borrowed object pointers through uintptr_t. The [example](../../examples/velox/native.c)
  owns adapter setup, command submission, error handling and readback.
- Browser hosts create one [webGPU](web.mjs) bridge per Wasm instance.
  Pass its env imports and the shader validator when instantiating Blood.
  Call hold(object) to get a BigInt handle and release(id) after its last use.
  The [example](../../examples/velox/web.mjs) owns the device and canvas.
- Only pass a live encoder during recording. The renderer retains its own
  resources, including a reference to the shoreline view across resize.
  Keep the device alive through renderer release.
