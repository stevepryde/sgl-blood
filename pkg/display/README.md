# sgl.display

Record camera and display passes into a host-owned encoder. The package
depends on the GPU interface, core types, math and image decoding. It can
run independently of a scene renderer.

Use `ExposurePass` for fixed exposure or histogram adaptation, `MotionTiles`
and `MotionBlurPass` for motion vectors, and `DepthOfFieldPass` for lens blur.
`DisplayPipeline` combines bloom, local exposure, tone mapping, SMAA,
spatial upscaling, sharpening and optional linear capture.

For individual effects, construct only the passes you need. See
[display_smoke](../../examples/display_smoke/) for the sequence from HDR
through bloom and AgX to an antialiased image. Pass a linear intermediate
from `ToneMapPass` into `SmaaPass`. Standalone tone mapping without local
exposure uses the global variants and needs no volume texture. SMAA tables
are decoded on first use. WebGPU hosts load `display.shaders.gz`.

## Ownership and submission

- Keep each pass on one device. Supply an `UploadContext` and borrow the
  input and output targets for recording. Views returned by a pass belong
  to that pass. Forget cached views before retiring caller textures.
- Submit the encoder, then call `settle(true)` on the passes used. On
  discard, call `settle(false)`. An exposure sample can use
  `settle_sample(.Sample)` to preserve the previous committed history.
- Release passes in reverse use order before releasing the underlying GPU.
  The host owns command submission, presentation and readback.

See the [pass contracts](../../specs/display.md) for formats, settings,
binding layouts and resource lifetimes.
