# sgl.fidelity

AMD FidelityFX Super Resolution 3.1.4 temporal upscaling for Blood. The package
uses FP32 compute shaders and the Core WebGPU resource set through
[sgl.gpu](../gpu/README.md). Vulkan and Direct3D 12 compile Slang on demand.
Metal loads precompiled libraries. WebGPU loads WGSL from the host shader pack.
Frame generation is outside this package.

Add `Dep { name: "sgl.fidelity", allow_ffi: true }` to the consumer. Request
`float32-filterable` and at least six storage textures per shader stage when
creating the device. Keep the device and queue alive until release.

## One context per temporal view

Create an upscaler and its caller-owned shared views once. This example
uses SGL's linear HDR color, infinite reversed depth and unjittered UV motion.

```blood
let desc = sgl.fidelity.ContextDesc {
    max_render_size: [1280,720], max_upscale_size: [1920,1080],
    flags: sgl.fidelity.Flags { bits: sgl.fidelity.ENABLE_HIGH_DYNAMIC_RANGE |
        sgl.fidelity.ENABLE_DEPTH_INVERTED | sgl.fidelity.ENABLE_DEPTH_INFINITE }
}
let fsr = sgl.fidelity.Upscaler.new(device,queue,desc)?
let shared = sgl.fidelity.SharedResources.new(device,desc)
```

Before drawing, apply the pixel jitter to the projection. After drawing,
record the upscale into the same command encoder. Supply sampled **views**
as inputs and a distinct RGBA16Float storage view as output.

```blood
let (x,y) = sgl.fidelity.jitter_offset(index,sgl.fidelity.jitter_phase_count(1280,1920))
let frame = sgl.fidelity.DispatchDesc {
    color, depth, motion_vectors:motion, exposure, output,
    render_size:[1280,720], jitter_offset:[x,y],
    motion_vector_scale:[-1280.0,-720.0],
    camera_near:std.f32.MAX, camera_far:near_plane,
    camera_fov_angle_vertical:fov_radians, frame_time_delta:elapsed_ms,
    reset:camera_cut
}
let result = try fsr.dispatch(encoder,shared,frame)
```

The host handles errors and submits the encoder. Submit before recording the
next frame with this context, since queue writes reuse uniform buffers.
After the last use, call `shared.release()` and `fsr.release()` exactly once,
including on error paths. Both owners are linear values.

See the [integration contract](../../specs/fidelity.md) for input formats,
reactive masks, tuning, reset and dynamic resolution. Run `blood test sgl.fidelity`
for host math and recording driver tests. The mock needs no shader pack. See
[provenance](PROVENANCE.md) for source revisions and licensing.

## Shader development

After editing the [Slang sources](shaders/slang), rebuild the host or run
[the Blood shader tool](../../docs/getting-started.md#shader-cache-and-authoring) with `metal`, `web` or `spirv` for the selected target.
The pack contains the 12 FSR passes and two depth helpers. Pipeline constants
select HDR, motion vector resolution, jitter cancellation and depth direction.
Only Vulkan and Direct3D 12 need the Slang compiler at runtime.

Direct Metal sorts layout entries by binding number before compacting resource
indices within each Metal resource class, so keep resource declarations in
ascending binding-number order (matching [kernel layouts](kernels.blood))
within each class. Explicit group 0 bindings retain the SDK indices with
offsets 0, 64, 128 and 192 for SRVs, UAVs, constants and samplers.
