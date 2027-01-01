# sgl.shadows

Directional cascades and screen-space contact shadows for a caller-owned GPU and command encoder.

Fit a camera or capture with `Cascades`. Call `CascadeShadowMaps.ensure` and draw your own casters between `begin_cascade_pass` and `end_cascade_pass`. Sample the returned array for lighting. `ContactShadowsPass` separately traces a projected light against camera depth.

The contact shader follows [Godot](LICENSE-godot.txt) and [Bend Studio](LICENSE-bend-screen-space-shadows.txt). The cascade and sampling code also credits [Filament](LICENSE-filament.txt).

Declare `Dep { name: "sgl.shadows", allow_ffi: true }` and provide `sgl.gpu.Driver`. WebGPU applications load `shadows.shaders.gz`. Native builds use the [shader pack](../../docs/getting-started.md#building-a-game).

See the [API contract](../../specs/shadows.md) and [headless example](../../examples/layer2_smoke/main.blood).
