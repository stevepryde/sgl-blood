# FSR 3.1.4 integration contract

The standalone [`sgl.fidelity` package](../pkg/fidelity/README.md) borrows the
host's device, queue, encoder and external views. The host owns submission,
device error scopes, presentation and the fallback on unsupported hardware.
Use one context per independent history. Allocate shared resources with the
same description. Recreate both when the allocation limits or flags change.

## Sizing and camera

`render_resolution` divides display dimensions by the selected ratio and
truncates. Native AA, Quality, Balanced, Performance and Ultra Performance use
1, 1.5, 1.7, 2 and 3 respectively. For positive widths, use `mip_bias` on
material sampling and `jitter_phase_count` for the Halton cycle. The jitter
index starts at zero and the phase count must be positive.

The maximum render dimensions must each accommodate a half-resolution surface
(at least two pixels per axis). Supply positive active dimensions within the
maxima. An omitted upscale size uses the maximum output size. Supply the
current render size every frame, including when using dynamic resolution.
The shader keeps previous sizes and jitter. Its phase count moves by one
toward a changed target per frame. A reset selects the target immediately.

Motion must reproject a current UV into the previous frame. The shader divides
the supplied scale by render dimensions, or display dimensions with
`ENABLE_DISPLAY_RESOLUTION_MOTION_VECTORS`. For SGL current-minus-previous UV
motion use the negative dimensions. Enable jitter cancellation only for
vectors containing projection jitter. Use vertical FOV in radians, frame time
in milliseconds, and the positive scene-unit to metre conversion. For
infinite reversed Z enable both depth flags, set camera_near to f32 MAX and
camera_far to the physical near plane. Supply the frame's pre-exposure
multiplier separately from the metered exposure texture.

## Texture views

| Field | Access and contents |
| --- | --- |
| color | Sampled jittered color at render size, typically RGBA16Float with the HDR flag |
| depth | Sampled Depth32Float or R32Float at render size, single sample |
| motion_vectors | Sampled RG16Float or equivalent, render or display size according to flags |
| exposure | Optional sampled 1×1 float multiplier. Zero handle selects unit exposure. Auto exposure overrides this input |
| reactive, transparency_and_composition | Optional sampled red channels at render size. Each absent view selects the zero 1×1 fallback |
| output | Writable RGBA16Float at upscale size, distinct from every input |
| out_reactive | Writable RGBA8Unorm at render size. Also request sampled usage to consume it as reactive |

The caller's `SharedResources` owns sampled and writable views at maximum
render size for reconstructed previous nearest depth (R32Uint), dilated depth
(R32Float) and dilated motion (RGBA16Float, XY). The upscaler retains bound
handles in up to two groups per kernel until eviction or release. Release the
caller's references independently. Keep the underlying resources usable
through submission.

## Recording

Optionally call `generate_reactive_mask` with opaque-only and pre-upscale
color before dispatch. Its independent uniform holds scale, threshold,
binary value and the tone map, inverse tone map, threshold and component-max
flags. Record at most one mask generation and one dispatch per context per
submission. The dispatch sequence is PrepareInputs, depth export, LumaPyramid,
ShadingChangePyramid, ShadingChange, PrepareReactivity, LumaInstability and
Accumulate. LumaPyramid runs an extra 1×1 tail above six mips. Sharpening
selects AccumulateSharpen followed by RCAS. DRAW_DEBUG_VIEW runs last.

The first dispatch resets history. Set reset after a camera cut, discarded
frame or discontinuity. The context advances on successful recording.
`configure` accepts an optional float. None restores the selected default.
Velocity and per-frame accumulation clamp to [0,1], mask and shading scales
to nonnegative values and minimum disocclusion accumulation to [-1,1].

The SDK's 37 words occupy the first 148 bytes of a 160-byte uniform buffer
on every backend. The device must enable float32 filtering, allow six storage textures
per stage and support a storage buffer of four bytes per maximum render pixel.
Creation rejects unsupported devices. Invalid handles represented by zero,
mismatched shared size and out-of-range active dimensions fail before recording.
With debug checking, invalid jitter, sharpness, FOV, zero pre-exposure or
zero motion scale return InvalidArgument. Native pointers must always be live.
