# Directional cascades and screen-space contact shadows

[`sgl.shadows`](../pkg/shadows/README.md) records work on the caller's encoder. Use one device and queue throughout. Keep borrowed handles alive through submission and release pass owners before the device. Sizes are physical pixels. Zero extents are invalid. Exceeding device limits reports `DeviceLimit`.

## Cascade fitting

`Cascades.camera_into` and `capture_into` reuse the caller's storage. A zero map edge or degenerate light produces no cascades. Camera fitting requires invertible view and projection matrices. The camera can supply an unclipped projection for a reflected view and NDC jitter to remove before fitting. An oblique near plane can exclude all receivers.

The count is clamped to one through four. Interior splits use 10%, 20% and 50% of the near-to-far interval as needed. The last split reaches the configured distance, capped at 8192. Neighbouring splits overlap by 20%. Capture fitting bounds a cube around the probe. Stabilized fitting snaps against the world origin and reserves a 20-unit caster margin.

`Cascade.write_bytes` appends an 80-byte record with four matrix columns, texel size, far bound, pancake padding and zero padding. `write_uniform_array` writes four records with unused slots zeroed.

## Depth storage and contact mask

`CascadeShadowMaps.ensure` owns one Depth32Float array, a sampled array view and up to four single-layer attachments. A zero count requests no work. A second growth in the same recording returns the displaced tentative array view for cache retirement. Pass indices are zero-based. The caller draws and ends each pass. The default clear value is zero for reversed depth.

`ContactShadowsPass.encode` takes a single-sample depth view and a homogeneous projected light. Off yields no mask. Enabled modes validate the depth extent before handling an axial light at infinity. A light with no screen-space travel at infinity yields no mask. Other lights clear an RGBA8 mask to fully lit and dispatch 256 lanes across the projected wave grid. Short, Medium and Long select separate shader variants.

Both owners return retired view IDs on settlement. Zero means no retirement. Discard restores the previously submitted resources. A submitted sample keeps replacement storage. Forget retired input views before reuse. Scene-specific caster selection, local light atlases and ray tracing remain the caller's responsibility.
