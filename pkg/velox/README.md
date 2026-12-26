# sgl.velox

Use [scene.blood](scene.blood) for public inputs and [renderer.blood](renderer.blood)
for the frame API. Add these members to a Blood workspace alongside your game
and give its package access to the host GPU symbols. The [example manifest](../../examples/velox/package.blood)
and [consumer](../../examples/velox/demo.blood) show the imports.

```blood
namespace game

pub fn sky(device: u64, queue: u64, encoder: u64, target: u64,
           width: u32, height: u32) needs { sgl.gpu.Driver } fails { sgl.velox.Error } {
    let settings = sgl.velox.Settings { width, height, format: .Rgba8Unorm }
    let renderer = sgl.velox.Renderer.new(device, queue, settings, sgl.velox.Scene {})?
    defer { sgl.velox.Renderer.release(move renderer) }
    renderer.encode(queue, encoder, target, sgl.velox.FrameInput {})?
}
```

The snippet shows one submission's recording. In a game, retain the linear
renderer across frames and release it once at shutdown. Use the same device
and queue throughout. See [host handles](../gpu/README.md) before integrating.

- Supply a single-sample RGBA8 or BGRA8 UNORM or sRGB view matching the
  settings. Append overlays to the encoder, submit once, then encode again.
  Queue writes feed the next submission. If you discard an encoded frame or
  change a caster texture, call `invalidate_shadows()`.
- Call `resize(width, height)` for positive extents. Skip minimized frames.
  Recreate for a different scene or output format. Host device errors belong
  to the caller's error scopes. Frame times are seconds. No history reset
  is needed on camera cuts.
- Positions use metres in a right-handed world with Y up and default forward
  along −Z. Supply an orthonormal camera and a vertical FOV in radians.
  Transforms use affine columns with nonzero orthogonal axes. The three mesh
  texture views are sRGB base color, linear tangent normals and linear packed
  occlusion, roughness and metallic. Caller texture handles may be released
  after construction. Order blended batches back to front.
- `set_instances(batch, placements)` replaces placements and invalidates
  affected shadow maps. An empty slice hides the batch. Set the local-space
  displacement bound on animated styles. Casters use their rest pose.
- Set a positive radius and range for each point light. Sun, optional spot,
  up to 64 direct lights and 1,024 emitters are set at construction. Sprites
  use world sizes and radians. Only supply timestamps if the device supports
  timestamp queries. The caller owns the query set and resolution.
- Ocean water lies at Y = 0. Its dense grid spans 96 m from the supplied XZ
  origin. White shoreline data means open water. An optional second view
  reflects across the height set by the frame. See [the example](../../examples/velox/demo.blood).
- Replace [DEFAULT_STYLE](shaders/style.blood) with a complete set of WGSL
  callbacks matching those signatures. Velox owns entry points, global
  variables and bindings. The [validator](../../tools/wgsl/) checks each
  supplied helper against a 256-iteration budget including nested calls.
  Construction reports invalid scenes or custom styles through `Error`.

Edit built-ins in [shaders/slang](shaders/slang) and run
[`scripts/compile-slang-velox.sh`](../../scripts/compile-slang-velox.sh) with Slang
2026.24.2 under `.local/slang`. It embeds Metal 3.1 and WGSL and validates
the default and Thalassa styles with Naga. Direct Metal uses the embedded MSL
for the default style. Custom styles and other backends use WGSL.

See the [contract](../../specs/velox.md) and [source history](PROVENANCE.md).
