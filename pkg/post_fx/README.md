# sgl.post_fx

Screen-space reflections (SSR) and temporal antialiasing (TAA) for a game
that supplies its own scene buffers. Either effect can run alone. The host
owns the device, queue, encoder, submission and error reporting through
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

Call `taa.settle(true)` after submission or `taa.settle(false)` if the frame
was abandoned. At shutdown call `TemporalAntiAliasing.release(move taa)`,
`ScreenSpaceReflection.release(move ssr)` and `PostFxContext.release(move context)`
in the `sgl.post_fx` namespace before releasing the device.

See the [frame contract](../../specs/post_fx.md) and
[upstream algorithm notes](PROVENANCE.md). This package ports
`crates/sgl-post-fx` at SGL revision `a5bdb34e44bba3e50072561d86806a347c5e0277`.
Paths and test names in the copied notes refer to that checkout.

Edit the 23 [Slang modules](shaders/slang/) and run
`scripts/compile-slang-post-fx.sh` with Slang 2026.24.2 in `.local/slang`.
It specializes SSR and TAA options offline, validates each WGSL variant with
Naga and embeds both WGSL and Metal 3.1 in [shaders](shaders/). Direct Metal
uses the MSL modules without a runtime translator. Declare resources in
binding order within each kind so Metal slots follow the pass layout.
The public `shader_source` function returns WGSL. The original `.fxh`
snippets remain available to callers composing custom modules.

The two binary tables are byte literals in [blue_noise.blood](blue_noise.blood).
The upstream DiligentFX licence is copied from `vendor/DiligentFX/License.txt`.
Include the [notices](../../THIRD_PARTY_NOTICES.txt) when distributing the effects.
