# sgl.post_fx

`sgl.post_fx` is SGL’s shared DiligentFX temporal middleware. It provides
screen-space reflections (SSR), temporal antialiasing (TAA) and blue noise.
Supply your own scene buffers to run either effect independently.

[`sgl.r3d`](../r3d/README.md) uses this package for `.Crystal` SSR and `.Taa`,
and implements Velvet SSR directly. Standalone camera and display passes
(auto exposure, bloom, local exposure, tone mapping, SMAA, FSR 1, depth of
field and motion blur) live in [`sgl.display`](../display/README.md);
MetalFX and FSR 3 temporal upscaling live in [`sgl.upscale`](../upscale/README.md)
(backed by the standalone AMD FSR 3.1.4 kernels in
[`sgl.fidelity`](../fidelity/README.md)).

The host owns the device, queue, encoder, submission and error reporting through
[sgl.gpu](../gpu/README.md). Add `sgl.post_fx` with `allow_ffi: true`.

Create the context and each effect once. The following calls run inside a
Blood function with `needs { sgl.gpu.Driver }`. All texture inputs are live
view handles. Width and height are the scene's render size.

```blood
let context = sgl.post_fx.PostFxContext.new(device, queue, sgl.post_fx.CreateInfo {})
let ssr = sgl.post_fx.ScreenSpaceReflection.new(device)
let taa = sgl.post_fx.TemporalAntiAliasing.new(device)
```

For each frame, prepare before rendering the scene.

```blood
context.prepare_resources(sgl.post_fx.FrameDesc { index, width, height }, sgl.post_fx.REVERSED_DEPTH)
ssr.prepare_resources(context, encoder, sgl.post_fx.HALF_RESOLUTION)
taa.prepare_resources(context, 0)
let offset = taa.get_jitter_offset(0)
let projection = sgl.post_fx.TemporalAntiAliasing.get_jittered_proj_matrix(base_projection, offset)
```

Render with the jittered projection and store the offset in the current
camera. Upload both cameras, record reflections, composite them into the
scene, then resolve TAA.

```blood
context.execute(previous_depth, current_camera, previous_camera)
let reflections = ssr.execute(mut context, encoder, sgl.post_fx.SsrInputs {
    color, depth, normal, material, motion, frame_time: seconds
})
// Composite ssr.get_ssr_radiance_srv() into lit_color when reflections is .Ready.
let status = taa.execute(context, encoder, sgl.post_fx.TaaInputs {
    color: lit_color, depth, motion, depth_motion: true
})
let result = if status == .Ready { taa.get_accumulated_frame_srv(false, 0) } else { lit_color }
```

After a `.Ready` result, `ssr.get_ssr_radiance()` and
`taa.get_accumulated_frame(false, 0)` borrow the corresponding RGBA16Float
`(texture, view_id)` pair. For exact readback, encode a copy from the texture
before submission. The TAA pair rotates with the frame index.

Call `taa.settle(true)` and `ssr.settle(true)` after submission. Pass `false`
when dropping the encoder so an abandoned frame cannot advance the next
resolve. At shutdown call `TemporalAntiAliasing.release(move taa)`,
`ScreenSpaceReflection.release(move ssr)` and `PostFxContext.release(move context)`
in the `sgl.post_fx` namespace before releasing the device.

See the [frame contract](../../specs/post_fx.md) and
[upstream algorithm notes](PROVENANCE.md). This package ports
`crates/sgl-post-fx` at SGL revision `a5bdb34e44bba3e50072561d86806a347c5e0277`.
Paths and test names in the copied notes refer to that checkout.

After editing the [Slang modules](shaders/slang/), rebuild the host or run
[the Blood shader tool](../../docs/getting-started.md#shader-cache-and-authoring) with `metal`, `web` or `spirv` for the selected target.
Vulkan and Direct3D 12 compile Slang at pipeline creation. Metal loads
precompiled libraries and WebGPU loads WGSL. SSR shares shader modules
across options with the same bindings and storage formats. Declare resources
in binding order within each kind so Metal slots follow the pass layout.

Pass `shader_source_for(device, file_name, macros)` to `PostFxTechnique.graphics`
or `.kernel` to select the device's format. The copy pass uses vertex entry
`screen` and fragment entry `copyColor` on native devices or `main` on WebGPU.
All three source helpers require `needs { sgl.gpu.Driver }`. With the WebGPU
pack, `shader_source(file_name, macros)` returns a complete WGSL pass. It
returns an empty string on native-only hosts. For an upstream `.fxh` include,
use `slang_snippet(file_name, macros)` on any target and
compose the calling shader in Slang. The snippet includes its dependencies
and forwards the supplied macros to Slang. For `SSR_TileLists`, define
`SSR_TILE_SIZE` and provide `g_TileList` and, when writing, `g_TileDispatch`.

The two binary tables are byte literals in [blue_noise.blood](blue_noise.blood).
See the [DiligentFX and DiligentCore licence](LICENSE-diligentfx.txt).
Include the [notices](../../THIRD_PARTY_NOTICES.txt) when distributing the effects.
