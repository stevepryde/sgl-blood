# sgl.gpu

[Driver](driver.blood) is the host interface used by the Blood renderer.
The package adapts texture formats and usage flags from Anomaly Blood's
[GPU package](https://github.com/anomalyco/blood/tree/v0.0.22/pkg/gpu)
under its [MIT licence](LICENSE-Blood). The hardware service is new.
Velox and the 2D renderer share the native and browser adapters. The package
ships independently of the upstream simulator.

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
  Pass its env imports when instantiating Blood. Velox also needs the shader validator.
  Call hold(object) to get a BigInt handle and release(id) after its last use.
  The [example](../../examples/velox/web.mjs) owns the device and canvas.
- Only pass a live encoder during recording. The renderer retains its own
  resources, including a reference to the shoreline view across resize.
  Keep the device alive through renderer release.

## Texture uploads and render passes

- Allocate upload destinations with `TEX_COPY_DST` and readback sources with
  `TEX_COPY_SRC`. `write_texture` writes one layer at mip zero with a texel origin
  and byte row pitch. Empty rectangles, short pitches and short slices are ignored.
  Include at least `(height - 1) * pitch + width * bytes_per_pixel` bytes.
  The final row needs no trailing padding.
- `sampler_filter` takes 0 for nearest and 1 for linear. Nearest disables
  anisotropy. `sampler` retains the linear behavior. For `view`, a layer count of
  1 gives a 2D view, 0 a single-layer array view, and 2 or more an array view.
- `pipeline_ex` accepts one to four triples of format code, blend mode and
  channel mask. Blend 0 replaces, 1 uses source alpha and preserves destination
  alpha, 2 adds, and 3 uses premultiplied source-over for color and alpha.
  Mask bits 1, 2, 4 and 8 select red, green, blue and alpha. Zero writes all.
  Fragment overrides are UTF-8 `NAME=number` lines, up to 32 entries with
  at most 63 bytes per numeric value. Use 0 or 1 for booleans and an empty
  slice for defaults. Vertex attribute encoding matches `pipeline`.
- `begin_mrt` takes one to four views, two flags per view and four clear
  floats per view. Load 0 clears and 1 loads. Store 0 discards and 1 stores.
  Depth is optional and has independent flags. A depth clear uses 1.
- `set_viewport` takes floating-point pixel bounds and a depth range.
  `set_scissor` takes integer pixel bounds. `draw_vertices` draws a range
  of a shared vertex stream, starting at the supplied first vertex.
  Finish each pass with `end`, which releases its handle.
