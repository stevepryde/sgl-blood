# Particle and ribbon rendering

[`sgl.vfx`](../pkg/vfx/README.md) records into a caller's encoder.
It requires `sgl.gpu.Driver` and no host capabilities. The caller owns the
device, queue, encoder, borrowed views and samplers, and submission.

## Recording and settlement

Bind each linear `ParticlePool` and `RibbonPass` to one nonzero
`UploadContext { device, queue }`. Keep inputs alive through submission.
Use one outstanding recording per owner. On any recording failure discard
the encoder and settle every participating owner, including CPU trails.

| Outcome | Particle and ribbon GPU state | CPU trail |
| --- | --- | --- |
| Submitted | `settle(true)` or `settle_sample(.Commit)` advances pending slots and the particle seed | `settle(true)` saves the working ring |
| Dropped | `settle(false)` or `settle_sample(.Discard)` keeps committed slots and seed, forgets transient bindings and restores displaced burst storage | `settle(false)` restores the last submitted ring |
| Submitted sample without advancing history | `settle_sample(.Sample)` keeps the committed slots and seed, retaining warmed resources | Use `settle(false)` to repeat the same sample |

Settlement clears pending simulation, draw counts and accumulated translation.
Before retiring sampled depth, flipbook or trail views use `forget_view(id)`
on each consumer, or `forget_inputs()` for all cached draw groups. Color and
reactive attachments are borrowed directly. Release both linear owners before
destroying the device. Once capacities, draw count and binding variants are
warm, unchanged workloads allocate no heap storage or GPU resources.

## Particles

`ParticlePool.new(gpu, capacity)` accepts 1 through 1,048,576 particles.
Each of two storage buffers starts with a 16-byte live-count header followed
by 48 bytes per particle (position and age, velocity and lifetime, size bits,
birth seed, reserved word and RGBA8). Each slot has 32 bytes of indirect
arguments, initially `[0,1,1,0,6,0,0,0]`. Compute reads offset 0 and draws
read offset 16. The 128-byte simulation buffer holds 112 bytes of parameters.
Each draw uses its own 160-byte uniform. Burst records use 64 bytes each,
grow geometrically, and retain displaced storage until settlement.

Record at most one `encode_simulate` before any draws, with up to 1,024
bursts. Prepare clears the destination slot. Simulation reads only the
committed slot, compacts survivors into the other slot and skips old particles
only on explicit reset. Emission interpolates between current and previous
emitter positions and advances each birth for its subframe age. Finalization
caps the live count, writes ceil(count / 64) workgroups and six vertices per
live instance. Motion of an emitter never resets live particles.

Add the sum of `rebase_origin(delta)` calls and `ParticleSimFrame.rebase_delta`
only to survivors. Births already use the new origin. Clamp elapsed seconds
to [0, 0.25]. Integrate velocity relative to wind plus two octaves of
divergence-free ABC flow, applying gravity and exponential drag, then advance
position by the mean of old and new velocities times elapsed seconds.

`encode_draw` uses the pending destination if simulated, otherwise the
committed slot. Multiple views may draw the same state. Project velocity onto
camera right and up. Below 0.0001 projected speed retain the original axes and
square quad. Otherwise limit the extra half-length to half the projected speed
times stretch scale, capped by the configured radius ratio. Use a radial
falloff with flipbooks off, a single cell in Step mode or interpolated adjacent
cells in Smooth mode. Inset cell edges by half a texel.

## Trails

`RibbonTrail.new(max_points)` preallocates two rings of 2 through 65,536
nodes. The first edit copies live committed nodes to working storage. Each
`push_point` adds Euclidean chord length to the previous arc coordinate.
While the last segment is shorter than `max(min_spacing, 0.0001)`, move its
head relative to the last anchor. Collapse coincident endpoints. When full,
evict the oldest point without renumbering retained distances. `step` adds
nonnegative elapsed time and removes expired tail nodes at age >= lifetime.
`rebase_origin` translates positions only. `clear` starts a new strip.

`RibbonPass.new(gpu, initial_max_nodes = 1024)` owns two pairs of 64-byte
node and 16-byte segment buffers. Upload into the uncommitted slot once
per recording. Fewer than two points produce no draw. Each segment instances
six vertices. Adjacent segments use the same per-node tangent and width.
Normalize the sum of unit chords, falling back to a nonzero chord or -Z.
Cross with the eye direction or surface normal. For a squared cross length
below 1e-8 use camera right or world X, switching to camera up or world Z
when the absolute dot with the first axis is at least 0.9. Normalize the
result. Surface strips lift along their normal. U is cumulative distance
times scale plus scroll.

```blood
pub struct RibbonStyle {
    mode: RibbonMode = .CameraFacing
    blend: BlendMode = .Alpha
    lifetime: f32 = 2.0
    color_start: [f32; 4] = [1.0; 4]
    color_end: [f32; 4] = [1.0, 1.0, 1.0, 0.0]
    width_scale: [f32; 2] = [1.0, 1.8]
    fade_in: f32 = 0.05
    fade_out: f32 = 0.45
    fade_distance: f32 = 0.25
    normal_offset: f32 = 0.02
    uv_scale: f32 = 0.25
    uv_scroll: f32 = 0.0
    reactive_scale: f32 = 0.65
    texture_view: u64 = 0
    texture_sampler: u64 = 0
    load_color: bool = true
    load_reactive: bool = true
}

pub fn RibbonPass.encode(mut r: RibbonPass, gpu: UploadContext, encoder: u64,
    color: Target, scene_depth: Target, reactive: Option<Target>, camera: VfxCamera,
    trail: RibbonTrail, style: RibbonStyle, timestamp: TimestampPair = TimestampPair {})
    needs { sgl.gpu.Driver } fails { VfxError }
```

## Targets and failures

Both draw paths load color and reactive attachments by default. A false load
field clears the corresponding attachment to zero. Sample Depth32Float
without binding it as a depth attachment. Smoothly fade over the positive
linear depth gap divided by fade distance, or use a hard test at zero fade
distance. Alpha and premultiplied inputs use premultiplied source-over.
Additive output preserves destination alpha. Optional R8Unorm or Rgba8Unorm
reactivity combines contributions as `r + (1 - r / 0.9) * dst`, where
`r` is scaled opacity or additive luminance clamped to [0, 0.9].

Reject zero required handles, a mismatched context, zero or mismatched
extents, multisampling, nonfinite camera matrices, zero XY projection scales,
invalid capacities and incompatible input combinations with `.InvalidFrame`.
Exceeding device texture, storage, buffer or dispatch limits gives
`.DeviceLimit`. Failed resource creation gives `.GpuAllocation` and leaves
constructed owners safe to discard, retry or release.
