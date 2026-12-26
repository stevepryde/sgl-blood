# fidelity

AMD FidelityFX Super Resolution 3.1.4 temporal upscaling for Blood. The package
uses FP32 compute shaders and the Core WebGPU resource set through
[sgl.gpu](../gpu/README.md). Direct Metal uses embedded MSL 3.1.
WebGPU, wgpu and the mock use embedded WGSL. Frame generation is outside this
package.

Add `Dep { name: "fidelity", allow_ffi: true }` to the consumer. Request
`float32-filterable` and at least six storage textures per shader stage when
creating the device. Keep the device and queue alive until release.

## One context per temporal view

Create an upscaler and its caller-owned shared views once. This example
uses SGL's linear HDR color, infinite reversed depth and unjittered UV motion.

```blood
let desc = fidelity.ContextDesc {
    max_render_size: [1280,720], max_upscale_size: [1920,1080],
    flags: fidelity.Flags { bits: fidelity.ENABLE_HIGH_DYNAMIC_RANGE |
        fidelity.ENABLE_DEPTH_INVERTED | fidelity.ENABLE_DEPTH_INFINITE }
}
let fsr = fidelity.Upscaler.new(device,queue,desc)?
let shared = fidelity.SharedResources.new(device,desc)
```

Before drawing, apply the pixel jitter to the projection. After drawing,
record the upscale into the same command encoder. Supply sampled **views**
as inputs and a distinct RGBA16Float storage view as output.

```blood
let (x,y) = fidelity.jitter_offset(index,fidelity.jitter_phase_count(1280,1920))
let frame = fidelity.DispatchDesc {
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
reactive masks, tuning, reset and dynamic resolution. Run `blood test fidelity`
for host math, generated shader verification and the recording driver tests. See
[provenance](PROVENANCE.md) for source revisions and licensing.

## Shader development

Edit the [Slang sources](shaders/slang) and run
`scripts/compile-slang-fidelity.sh` with Slang 2026.24.2 installed under
`.local/slang`. The script compiles the 12 FSR passes and two depth helpers,
validates every WGSL variant with Naga and updates the Blood modules in
`shaders/`. Both targets ship precompiled from Slang. Direct Metal needs
neither Naga nor libslang to run these kernels.

Direct Metal sorts layout entries by binding number before compacting resource
indices within each Metal resource class, so keep resource declarations in
ascending binding-number order (matching [kernel layouts](kernels.blood))
within each class. Explicit group 0 bindings retain the SDK indices with
offsets 0, 64, 128 and 192 for SRVs, UAVs, constants and samplers.
