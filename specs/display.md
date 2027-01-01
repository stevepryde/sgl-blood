# Camera and display pass contract

[`sgl.display`](../pkg/display/README.md) records camera effects and
presentation into a host-owned encoder. Each pass can run independently.
`DisplayPipeline` combines bloom through presentation. Exposure, motion
blur and depth of field remain separate. The [standalone example](../examples/display_smoke/main.blood)
records exposure, bloom, tone mapping and SMAA without a scene renderer.

## Inputs and ownership

Use one device per pass and one set of temporal resources per independent
view. `UploadContext` borrows the device and queue. A `Target` describes
a texture, view, pixel extent, format and sample count. Supply live views
with matching metadata, nonzero dimensions and the required sampling or
attachment usage. Resolve multisampling before these passes. Keep inputs
distinct from attachments being written. WebGPU hosts load
`display.shaders.gz` before creating pipelines.

- Supply linear HDR scene color, normally RGBA16Float. Exposure is the
  multiplier in a 1×1 R32Float view. Standalone passes that accept optional
  exposure use 1 when absent. A missing bloom contribution has zero weight.
- Motion XY is unjittered current minus previous UV, with Y down. Depth
  uses infinite reversed Z. Supply the positive near distance in metres.
  Motion and depth share the render extent, which can differ from the
  antialiased HDR frame size.
- `Output.texture` writes linear values to floating-point and sRGB
  attachments. Other normalized targets receive shader-encoded sRGB.
  `Output.surface(target, linear)` rejects a linear request on an sRGB
  attachment. `encodes_srgb` selects transfer in the shader. An sRGB
  attachment performs its own transfer.
- The host owns submission, presentation, error scopes, query resolution
  and readback. Submit or discard before reusing a pass's upload buffers.
  Call `settle(true)` after submission and `settle(false)` on discard.
  Discard cannot undo queue writes or submitted commands.

A returned intermediate borrows its producing pass's resources. Keep the
owner alive through use. Call `forget_view(id)` on consumers before retiring
an input view. Release consumers before producers, then external textures
and the device. A pass reuses targets, pipelines and binding storage after
warming for a fixed configuration and set of inputs. Resizing or changing
enabled features can replace targets. A failed allocation must leave the
owner releasable and safe to retry. Drop the affected encoder.

`DisplayError` distinguishes invalid frame inputs, exceeded device limits,
failed GPU allocations and lookup decode errors. Extent checks reject a
zero dimension with `.InvalidFrame` and over-limit sizes with `.DeviceLimit`.
Compute extents also respect the workgroup count limit. The
[shader pack](../tools/shader_tool/display.blood) specifies entry points
and binding groups for the [display shaders](../pkg/display/shaders/slang/).

## Exposure

`ExposurePass.new(gpu)` initializes two unit exposure targets.
`committed_output()` returns the last committed view. `output()` selects
the pending view when present. Fixed exposure writes `2^stops` to the
other view. `prepare_fixed` makes it available before scene rendering.

`encode(gpu, encoder, frame, exposure, ms, valid)` meters the scene when
automatic exposure is enabled. The first automatic frame and invalid
history reset adaptation to the target. Subsequent steps use separate
brightening and darkening speeds in stops per second and slow within
1.5 stops of the target. A long frame cannot overshoot. Clamp the correction
to the configured range before computing `2^(stops + correction)`.

The first dispatch meters 64×64 pixel tiles into 64 bins with a 16×16
R8Unorm mask. Apply authored stops before measuring Rec. 709 luminance
over log₂ luminance [−8, 8]. The second dispatch uses the 10th to 90th
percentiles, excludes near-black samples from the mean and clears the
histogram. Compensation interpolates linearly between at most eight finite
points of strictly increasing log luminance. The desired correction is
compensation minus mean log luminance. Group 0 binds the 128-byte settings,
scene, mask, histogram, correction and output at slots 0 through 5.

`settle_sample(.Commit)` advances the output index and automatic mode.
`.Sample` keeps the committed view and mode after a submitted sample.
`.Discard` also drops cached input groups. All three clear the pending
selection. Ordinary settlement maps submission to commit and cancellation
to discard.

## Motion and focus

`MotionTiles.encode(gpu, pass, motion, frame, render_size, amount)` takes
an open compute pass. It multiplies UV velocity by frame size and amount,
and maps frame pixels to motion texels by render size divided by frame
size. `encode_scaled(gpu, pass, motion, frame, velocity_scale, scale)`
accepts both scales directly. The two float pairs occupy 16 bytes.

The first dispatch finds the longest velocity and spread in each 32×32
tile. The second reduces a 3×3 tile neighbourhood. Both images are
RGBA16Float with dimensions rounded up to whole tiles. The returned view
is the neighbourhood result. The pass validates the frame before compiling
or reusing targets and binds both kernels before dispatching either.
A failed bind, `forget_inputs()` or `settle(false)` releases both groups.
`settle(true)` keeps them for reuse. `compile(device)` can warm the kernels
before the first frame.

`MotionBlurPass.encode` returns the input unchanged if the shutter is
absent or history is invalid. Otherwise it runs both tile reductions and
a depth-aware blur to a frame-sized RGBA16Float target. Its additional
eight bytes carry the near distance and history frame count.

`DepthOfFieldParameters.resolve` computes focal length as half the sensor
height divided by the tangent of half the vertical field of view in radians.
Use positive finite lens values, focus beyond the focal length and at least
one ring. An absent lens bypasses `DepthOfFieldPass.encode`. An active lens
requires two storage textures per stage. Tile reduction and dilation feed
a half-resolution prepass, bokeh filter and postfilter, followed by a
full-resolution RGBA16Float upsample. Round tile and half sizes up.
Only the exposure histogram and focus tile reduction use subgroup variants
when `supports_subgroups(device)` is true.

An unsubmitted resize preserves the previous focus targets for rollback.
`settle_targets(submitted)` returns the retired output view ID, or zero.
Only submitted frames advance the idle count. After 120 consecutive
inactive submissions the pass releases its targets. `active(recording)`
selects pending or submitted activity.

## Bloom and local exposure

`BloomPass.encode(gpu, encoder, frame, exposure, intensity, compact = false)`
returns no output and records no work for nonpositive or nonfinite intensity.
Otherwise, downsample the scene into at most five mip levels, then blend
back toward level zero. Scale the first level to 512 pixels high subject
to device limits and preserve aspect ratio within pixel rounding. Request
RG11B10Ufloat only when `supports_compact_hdr(device)` permits it. The
default is RGBA16Float. `BloomOutput` pairs the first view with
`bloom_factor(intensity, 0)`, the share of scene color replaced by bloom.

`LocalExposurePass.encode` takes the scene, optional exposure and bloom,
and separate highlight and shadow contrasts. Clamp each contrast to [0, 1]
and replace nonfinite values with 1. A neutral pair returns no output
without allocating a grid. Active local exposure requires two storage
textures per stage. The grid has at most 64 cells on its longest spatial
axis and 13 luminance slices. Seven dispatches build the grid and means,
blur along three grid axes, blur the means along two axes and upsample
the base layer fourfold. `LocalExposureOutput` borrows the filtered grid
and base views and carries both contrasts.

## Tone mapping and presentation

`ToneMapPass.encode` uses the supplied exposure, bloom and local exposure
outputs. Pass the same inputs used for metering local contrast. The
160-byte grading uniform carries white balance, tonal range controls,
global grading and the operator. Choose Khronos PBR Neutral, ACES Filmic
or AgX. AgX supports the default, Punchy and Golden looks.

Group 0 supplies scene, bloom, linear sampler and bloom weight. Group 1
binds exposure and grading at 0 and 1. With local exposure, slots 3–5
add grid, base and settings. With no local input, standalone tone mapping
uses the `present_global*` entries and allocates neither local settings
nor a 3D texture. The combined pipeline uses the full layout with neutral
lookup resources when local contrast is disabled.

For a separate SMAA pass, set `intermediate_linear = true` and provide
an undithered linear destination. Standalone tone mapping leaves SMAA to
`SmaaPass.encode`, which requires equal input and output dimensions. Its
first use decodes and uploads the 160×560 RG8Unorm area and 66×33 R8Unorm
search tables. Edge detection, stencil-masked weight calculation and
neighbourhood blending use the selected Low, Medium, High or Ultra preset.
The blend can also write a linear intermediate.

`DisplayPipeline.encode(gpu, encoder, frame, exposure, config, output)`
records bloom, local contrast, grading and tone mapping, then optional
SMAA, spatial upscaling and sharpening in that order. SMAA runs at scene
size. FSR 1 EASU upscales in gamma-2 space. RCAS uses strength
`2^(2 * sharpness − 2)` and decodes its result to linear color.
Only final output receives debanding dither and the selected transfer.

With `capture_linear`, the pipeline returns an undithered output-sized
RGBA16Float target and copies it to the output. Otherwise it returns the
output target. Call `mark_submitted()` to expose the capture through
`capture_target(false)` outside recording. `ToneMapPass.copy_to_output`
presents an existing linear image. It requires matching, nonzero extents
even when a prior call has initialized the sampler.

## Timing

`GpuTiming.begin_frame` resets reservations for a host-owned query set.
Each reservation uses a start and end timestamp, up to the capacity or
128 passes. An unavailable pair disables timestamps for that pass. Use
`encode_timed` on bloom, tone mapping, SMAA or the pipeline, or supply
a reservation callback to `DisplayPipeline.encode_with_timer`. Exposure
consumes the next pair set by `set_timestamp`. Motion blur, depth of field
and local exposure accept an optional pair directly. After completion,
`decode` converts ticks using the device period in nanoseconds, groups
passes by name and counts overlapping intervals only once.
