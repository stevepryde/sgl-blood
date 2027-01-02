# sgl.gpu

[Driver](driver.blood) is the host interface used by the Blood renderer.
The package adapts texture formats and usage flags from Anomaly Blood's
[GPU package](https://github.com/anomalyco/blood/tree/0d07ddcf89721ce27cff19f8a346029fc0f28937/pkg/gpu)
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

- [Native hosts](../host/README.md#building-native-binaries) use
  [Metal](../../tools/metal/) on macOS, [Vulkan](../../tools/vulkan/) on
  Linux and [Direct3D 12](../../tools/d3d12/) on Windows. These backends
  use [Slang](../../docs/getting-started.md#2-slang-shaders).
  Driver limit 30 selects WebGPU (0), Metal (1), Vulkan (2) or D3D12 (3).
  Query adapter limits before opting into ray queries, binding arrays,
  subgroups or MetalFX.
- Browser hosts create one [webGPU](web.mjs) bridge per Wasm instance.
  Pass its env imports when instantiating Blood.
  Call hold(object) to get a BigInt handle and release(id) after its last use.
  See the [Velox host](../../examples/velox/web.mjs) for custom shaders
  and the [retained renderer](../../examples/r3d_web/web.mjs) for
  asynchronous planning and image readback.
- Only pass a live encoder during recording. The renderer retains its own
  resources, including a reference to the shoreline view across resize.
  Keep the device alive through renderer release.

## Browser shader packs

The [game build](../../docs/getting-started.md#building-a-game)
places `sgl-gpu.mjs` and the shader files in `out/`. For a custom Wasm
output directory, set `SGL_WEB_OUT` to that directory. Load only the
packages you use. R3D also uses Display, AO, Sky, Shadows, Fidelity and Post FX.
Standalone display passes use `display.shaders.gz`. Load `ao.shaders.gz`,
`sky.shaders.gz` or `shadows.shaders.gz` for their respective passes and
`fidelity.shaders.gz` for `sgl.upscale`.
Load `vfx.shaders.gz` for [particles and ribbons](../vfx/README.md).
Standalone renderers can load `velox.shaders.gz` or `r2d.shaders.gz` by itself.
Serve the files as ordinary binary downloads. The bridge decompresses them
once during loading.

```js
import { loadShaderPacks, webGPU } from "./sgl-gpu.mjs";

const shaders = await loadShaderPacks("r3d.shaders.gz", "display.shaders.gz", "ao.shaders.gz", "sky.shaders.gz", "shadows.shaders.gz", "fidelity.shaders.gz", "post_fx.shaders.gz");
const bridge = webGPU(() => instance.exports.memory, shaders);
const { instance } = await WebAssembly.instantiateStreaming(fetch("game.wasm"), { env: bridge.env });
```

A host that supplies every shader itself can omit the second argument.
Custom drivers implement `sgl_shader_asset` using the byte counts in
[driver.h](driver.h). A missing key returns zero.

## Browser pipeline planning

The normal Driver calls create pipelines synchronously. During loading,
use `compilePipelines` to compile the variants reached by a synchronous Wasm
export. Here the application's `plan` export calls `Renderer.compile` outside
an open frame and returns its status.

```js
const encoder = bridge.hold(device.createCommandEncoder());
try {
  const ok = await bridge.compilePipelines(() => wasmExports.plan(scene, encoder));
  if (!ok) throw new Error("Scene planning failed");
} finally {
  bridge.release(encoder);
}
```

The bridge runs the callback once. Render and compute pipelines share a
limit of six concurrent async creations. Pass a second argument such as
`{ concurrency: 4, onProgress(done, total) { … } }` to change the limit
and receive counts after planning and after each job settles. An empty
plan reports `(0, 0)` once. Missing async methods fall back to synchronous
creation. Await the plan before rendering or starting another plan.
It returns the callback's result after all jobs settle.

Each device caches up to 128 shader modules by exact WGSL source, evicting
the oldest on insertion. Each request still owns a separate handle.

Discard the planning encoder without finishing or submitting it. During the
callback the bridge skips pipeline binds, draws and dispatches. Resource
creation, queue uploads and other encoder commands still run. The bridge
never submits or replays the plan. Variants first reached outside planning,
including explicit probe work, still compile synchronously.

If planning or progress reporting throws, the bridge stops starting new
jobs and waits for in-flight creations. A pipeline rejection alone lets
the remaining jobs finish. In either case the plan rejects. Release the
affected Wasm owners and recreate their caches before retrying. A failed
handle cannot be bound. Losing a participating device rejects the plan
immediately and invalidates pending handles and any pipelines the plan
already created on that device, even if compilation stalls.
The host still handles device recovery and WebGPU error scopes, including
validation errors from synchronous creation.

## Texture uploads and render passes

- Allocate upload destinations with `TEX_COPY_DST` and readback sources with
  `TEX_COPY_SRC`. `write_texture` writes one layer at mip zero with a texel origin
  and byte row pitch. Empty rectangles, short pitches and short slices are ignored.
  For uncompressed color textures include at least `(height - 1) * pitch + width * bytes_per_pixel` bytes.
  The final row needs no trailing padding. The compressed formats in
  this package use 16 bytes per 4×4 block. Round up both dimensions to
  whole blocks and specify rows per image in block rows.
- `sampler_filter` takes 0 for nearest and 1 for linear. Nearest disables
  anisotropy. `sampler` retains the linear behavior. For `view`, a layer count of
  1 gives a 2D view, 0 a single-layer array view, and 2 or more an array view.
- `pipeline_ex` accepts one to four triples of format code, blend mode and
  channel mask. Blend 0 replaces, 1 uses source alpha and preserves destination
  alpha, 2 adds, and 3 uses premultiplied source-over for color and alpha.
  Mode 12 uses the same color blend and attenuates destination alpha by
  `1 - source alpha` without adding source alpha. This lets a flat sprite
  cover light layers while fading the normal-map weight behind it.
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

## Compute, mip views and copies

Use `TextureFormat.code()` for the numeric format in host descriptors.
`texture_ex` takes a mip count after the layer count. `view` exposes the
whole chain. `view_mip` selects a base and count for both layers and mips.
A zero format inherits the texture format. RGBA8 and BGRA8 textures also
allow their matching linear or sRGB view. Use one mip per storage binding.

`layout_ex` takes up to 64 groups of four u32 words. Each gives a binding
number, stage mask (vertex 1, fragment 2, compute 4), kind and format.
[driver.h](driver.h) lists the kinds. Kind 18 samples filterable float 3D
textures and 29 samples unfilterable float 3D textures. For dynamic uniforms
(kind 28), pass up to 64 byte offsets in binding-number order to
`set_group_dynamic` or `set_compute_group_dynamic`.
Write-only, read-only and read-write storage textures require
a format and all other kinds require zero. On Direct3D 12, bind all three
storage texture modes as UAVs (`u` registers), including read-only storage.
Use a sampled texture binding for an SRV (`t` register).
Malformed descriptors return zero. Device-specific support and pipeline compatibility are checked by
WebGPU. Limit selector 3 reports whether the device enabled the native
adapter-specific texture format feature or WebGPU's `texture-formats-tier2`.
Selector 4 reports the device limit
for storage textures per shader stage. Selector 5 reports whether the device
enabled float32 filtering.

Create a `compute_pipeline` with one or two layouts, an entry point and the
same override encoding as `pipeline_ex`. Between `begin_compute` and
`end_compute`, bind the pipeline and groups, then call `dispatch` with
workgroup counts or `dispatch_indirect` with a byte offset into a
`BUF_INDIRECT` buffer holding three u32 counts. Timestamp arguments follow
`begin`. Ending consumes the pass. Release the pipeline as `COMPUTE_PIPELINE`.

Outside a pass, `clear_buffer` zeros a byte range in a copy destination.
`copy_texture` copies an extent from one mip and array layer to another,
starting at XY zero. Both textures need their corresponding copy usage.
