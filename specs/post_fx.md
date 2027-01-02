# DiligentFX SSR, TAA and blue noise frame contract

[`sgl.post_fx`](../pkg/post_fx/README.md) provides shared DiligentFX temporal
middleware for screen-space reflections (SSR), temporal antialiasing (TAA)
and blue noise. This contract applies to `.Crystal` SSR and `.Taa` in `sgl.r3d`.
Velvet SSR remains in the [renderer](r3d.md). Camera and display stages
(auto exposure, bloom, local exposure, tone mapping, SMAA, FSR 1, depth of
field and motion blur) follow the [`sgl.display` contract](display.md),
MetalFX and FSR 3 temporal upscaling follow the [`sgl.upscale` contract](upscale.md),
and the standalone AMD FSR 3.1.4 temporal upscaler follows the
[`sgl.fidelity` contract](fidelity.md).

Record passes into a caller-owned encoder. All operands belong to the
same device. Prepare the context before the effects. Run the context once
after scene rendering and before either effect. Submit each frame before
uploading the next frame's uniforms.

## Shared inputs

- Use nonzero render dimensions and a wrapping u32 frame index. The output
  dimensions and `TEMPORAL_UPSCALING` flag are frame metadata. Both effects
  produce render-sized images. Combine flags with bitwise OR within each
  effect. Use `NONE` for the default.
- Use column-major matrices, view-space +Z forward, and device depth in
  [0, 1]. Call `set_clip_planes(near, far)` or pass far first and set
  `REVERSED_DEPTH`. Supply the previous depth view until the frame completes.
- A camera occupies 576 bytes. Two cameras followed by the 64-byte clip
  transform occupy 1,216 bytes. Each transform entry accumulates four f64
  products of the previous view-projection and current inverse view-projection
  before conversion to f32. Uniform words are little-endian.
- Motion XY is unjittered current minus previous NDC. Use motion scale
  `[2.0, -2.0]` for UV motion with Y down. SSR needs four channels. Z holds
  previous minus current view-space Z where W is positive. Set TAA's
  `depth_motion` when these channels exist. WebGPU view handles carry no
  queryable source format.
- Blue noise is lazy. The first request after context execution writes two
  128×128 RG8Unorm textures for sequence `index % 256`. Direct Metal dispatches
  16×16 groups of 8×8 threads. Portable devices draw a triangle at first
  vertex `3 * (index % 256)` to avoid requiring optional storage formats.
  Color copy uses a linear clamp sampler and a destination-format-specific pipeline.

## Reflections

Supply linear color, unit world normals, material roughness, motion and depth.
`PREVIOUS_FRAME` selects previous color reprojection. `HALF_RESOLUTION`
traces at floor-half size, clamped to one texel per axis. The output is
premultiplied RGBA16Float. Composite RGB plus (1 − alpha) times the environment.

The depth chain starts at scene depth. Two compute kernels write levels
1–3 and 4–6, skipping empty ranges. The top level is the lesser of six and
floor(log2(max(width, height))). The 224-byte uniform starts with 64 bytes of
SSR attributes. The host caps the requested mip at the top level and traversal
at 256 lookups. Frame time advances the transition in seconds. A nonpositive
transition duration selects full weight immediately.

The mask kernel also lists full-resolution rays. Half resolution adds a
separate listing kernel. Intersection uses the indirect ray count. Dilation
lists denoiser tiles for indirect spatial reconstruction, temporal accumulation
and bilateral cleanup. Conventional depth uses RGBA32Float for reconstructed
variance and depth. Reversed depth uses RGBA16Float. Compact storage formats
require the native adapter-specific format feature or WebGPU's
`texture-formats-tier2` on the device.

First use, discontinuities, explicit reset, resize, depth convention changes
and half-resolution changes clear reflection histories. A repeated frame index
reuses that frame's reset decision. A pending pipeline clears the output.

Call `ScreenSpaceReflection.settle(false)` after dropping an encoder to restore
the previous frame index, reset decision and transition time on unchanged
targets. Call `settle(true)` after submission. Callers that omit settlement
accept the last execution when they record the next one. Settlement cannot
undo GPU writes that have already been submitted.

## Temporal antialiasing

Use an independent accumulation index per sequence. Prepare before querying
jitter. Restart frames use zero jitter. Otherwise the 16-phase Sobol
sequence returns NDC offsets. On cuts also use zero jitter and request reset.
The resolve uses a 112-byte uniform with motion, jitter, both depth projections,
the clip transform's Z and W rows, and flags. Up to two responsive masks
supply red-channel coverage. Rigid motion reduces reuse. Background changes
reset sky pixels. Camera movement ignores projection jitter.

The frame's low bit selects the RGBA16Float write target. Read the other
target as previous history. A reset or frame gap invalidates old samples.
For a prepared sequence, `get_accumulated_frame(previous,index)` borrows the
copy-source texture and its sampled view until resize or release. Use the
current image only after a ready resolve.
Settle once per frame to commit or roll back all touched sequence indices.
A pending resolve leaves continuity untouched and the caller uses its input.

## Ownership

Pipelines compile synchronously through the GPU driver. Bind groups retain
views across frames. Call `forget_inputs()` on the effects and context to drop
those references when replacing inputs while idle. Returned views are borrowed
until resize or release. The caller keeps ownership of all supplied inputs.
