# sgl.vfx

Draw particle bursts and connected trails on a caller-owned GPU. Declare
`Dep { name: "sgl.vfx", allow_ffi: true }` and provide `sgl.gpu.Driver`.
WebGPU needs only `vfx.shaders.gz` for these passes. Native builds use the
[shader archive](../../docs/getting-started.md#building-a-game).

1. Create a `ParticlePool` with a live particle limit. For each trail, create
   a CPU `RibbonTrail` and a GPU `RibbonPass`. Keep these owners across frames.
2. On an origin change, call `rebase_origin` on each pool and trail **before**
   adding points. Supply both ends of each burst in the new coordinates.
3. Call `encode_simulate` once with the frame's bursts. Pass an empty slice
   to age existing particles. Skip simulation to freeze them.
4. Age the trail with `step`, append the emitter with `push_point`, then
   call `RibbonPass.encode` and `ParticlePool.encode_draw` after opaque
   rendering. Supply matching single-sample color and sampled reversed-Z
   depth views. An optional reactive target feeds temporal upscaling.
5. Call `settle(true)` on all three owners after submission. If recording
   fails, drop the encoder and call `settle(false)`. Evict retired inputs
   with `forget_view` and release the GPU owners before the device.

See the [contract](../../specs/vfx.md) for draw styles, limits and rollback.
The dense particle list draws on [Wicked Engine](LICENSE-wicked.txt) and
the reactive mask uses the [FidelityFX](LICENSE-amd-fidelityfx.txt) cap.
