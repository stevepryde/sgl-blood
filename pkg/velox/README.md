# sgl.velox

Use [scene.blood](scene.blood) for public inputs and [renderer.blood](renderer.blood)
for the frame API. Add these members to a Blood workspace alongside your game
and give its package access to the host GPU symbols. See the [native manifest](../../examples/velox_native/package.blood) and
[Blood main](../../examples/velox_native/main.blood) for a complete `sgl.host` example.
The [shared scene code](../../examples/velox/demo.blood) also supplies the Wasm exports
used by the [WebGPU page](../../examples/velox/index.html).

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

## Game styles

Omit `Scene.style` for the default renderer. The host's shader pack supplies
`DEFAULT_STYLE`. The example pack also includes
[Thalassa](../../examples/velox/thalassa.slang). Metal loads precompiled
libraries and specializes their function constants for the scene. WebGPU
loads WGSL, while Vulkan and Direct3D 12 load Slang.

To customize the style, copy
[style.slang](shaders/slang/style.slang) and implement the full set of
callbacks. Use the types and scene getters in [style_api.slang](shaders/slang/style_api.slang)
and the [weather helpers](shaders/slang/weather.slang). Velox owns entry
points and bindings. All callbacks can read `cam`. Material callbacks can
read `mat`. Only water fragment callbacks can sample `coast`.

Run the [Blood shader tool](../../docs/getting-started.md#shader-cache-and-authoring) with Slang 2026.24.2
under `.local/slang`, or pass `--slangc` with the path to that compiler.

```sh
out/sgl-shaders velox game/style.slang --namespace game --name MY_STYLE -o game/style.blood
```

Set `style: .Some(MY_STYLE)` in the scene. The generated `Style` contains
WGSL for WebGPU, Metal 3.1 source for Metal and a complete Slang module for
Vulkan and Direct3D 12. Treat it as compiled game code. The generator checks
types, pass resource visibility and the 256-iteration budget for each
function, including nested calls and unused helpers. Renderer construction
specializes the selected module for the scene.

Regenerate custom styles whenever the renderer shaders or game callbacks
change. To rebuild the built-in styles and Thalassa, run
`out/sgl-shaders pack metal --examples` with `metal`, `web` or `spirv`
for the target platform.

See the [contract](../../specs/velox.md) and [source history](PROVENANCE.md).
