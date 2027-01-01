# sgl.upscale

Temporal upscaling with FSR 3 and MetalFX for a caller-owned GPU and command encoder.

Use `Quality.render_size` to choose the input resolution. Call `Upscaler.prepare` before drawing, apply its optional jitter to the projection, and keep the unjittered camera for motion. Supply HDR color, reversed depth and motion to `encode`. Pass the returned target to [display](../display/README.md).

For FSR 3, call `generate_reactive_mask` between the opaque and composite captures and `encode`, then assign the result to `UpscaleInput.reactive`. Both captures must survive until submission. The [FidelityFX package](../fidelity/README.md) supplies the AMD FSR 3.1.4 kernels and [license](../fidelity/LICENSE-sp-fidelity.txt).

Declare `Dep { name: "sgl.upscale", allow_ffi: true }` and provide `sgl.gpu.Driver`. WebGPU applications load `fidelity.shaders.gz`. Native builds use the [shader pack](../../docs/getting-started.md#building-a-game).

See the [API contract](../../specs/upscale.md) and [headless example](../../examples/layer2_smoke/main.blood).
