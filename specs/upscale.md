# Temporal upscaling with FSR 3 and MetalFX

[`sgl.upscale`](../pkg/upscale/README.md) records work on the caller's encoder. Use one device and queue throughout. Keep borrowed handles alive through submission and release pass owners before the device. Sizes are physical pixels. Zero extents are invalid. Exceeding device limits reports `DeviceLimit`.

## Backend and frame lifecycle

`Upscaler.new()` starts without a backend. `prepare(gpu, render_size, upscale_size, backend, history_valid)` accepts one outstanding frame. Both sizes must be nonzero and fit the device and dispatch limits. Neither render dimension may exceed its output dimension.

- `.Off` selects no upscaler. `.Auto` and `.MetalFx` try supported MetalFX first, then FSR 3. `.Fsr3` only requests FSR 3. An unavailable temporal backend yields no jitter and `encode` returns the input color.
- A MetalFX encoding failure retries FSR 3 in that frame with the same jitter. A failed backend stays disabled on this owner. Check `active_backend()` after encoding.
- Jitter pixels are top-down. NDC jitter is twice the pixel offset divided by render size, with Y negated. The sequence advances only after submission. `Quality` uses the [FSR 3 ratios](fidelity.md).

## Resources and history

Use single-sample linear HDR color, reversed depth, and current minus previous UV motion at render size. Both backends multiply motion by the negative render dimensions. MetalFX requires texture handles as well as views. Exposure, when provided, is 1×1. Reactive and composition masks must match render size. `UpscaleInput.infinite_reverse_z` takes the near distance from the projection and uses an infinite reversed-Z frustum.

`generate_reactive_mask` compares opaque-only and composited colors. It validates both inputs and any supplied output even when the backend skips generation. FSR 3 writes an RGBA8 storage target, owned by the caller if supplied. The default scale is 0.9 after tone mapping and maximum-component selection.

Call `settle(true)` after submission or `settle(false)` after dropping the encoder. Discard restores the previous image parity, frame constants, jitter and replaced targets. An invalid history passed to `prepare` isolates the reset from a previously submitted FSR context. `retire_previous` gives up rollback of replaced resources. Use it only when that replacement is permanent. Call `forget_inputs` before retiring borrowed views.
