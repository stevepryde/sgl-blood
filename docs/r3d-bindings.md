# Shading and GPU bindings

## Layer 2a · Shared shading library

Author [built-in passes](r3d-examples.md#change-a-built-in-shader) in
[Slang](../pkg/r3d/shaders/slang/). Metal loads compiled libraries from the host pack and specializes function constants.
Vulkan and Direct3D 12 compile the selected entry with pipeline constants
on demand. Metal also uses Slang for custom R3D programs.

[The pack builder](../tools/shader_tool/) lowers the same Slang to WGSL for
WebGPU. The browser loads `r3d.shaders.gz`, `display.shaders.gz`, `ao.shaders.gz`,
`sky.shaders.gz`, `shadows.shaders.gz`, `fidelity.shaders.gz` and
`post_fx.shaders.gz` and supplies shader assets on
demand. Raster variants share code across layouts. WebGPU checks statically
used resources, so the pack selects the fallback code for absent bindings
before pipeline specialization.

The scene registers compiled game assets. Blood inserts the selected
callback between the pack's `_before` and `_after` fragments at pipeline
creation. The game supplies its parameter record. The renderer supplies
context types, helper functions and resource bindings. Custom trace stages
already contain a complete portable WebGPU module.

### Uploads

The public vertex records in `sgl.r3d.low_level` are `PackedVertex`,
`UvRect`, `InfluenceRecord`, `MorphDeltaRecord` and `GlowVertex`.
Use `record.pack_bytes()` for one record or `record.write_bytes(mut out)`
to append to an existing byte vector. Each type's `BYTE_SIZE` is the
serialized stride. The packers write little-endian words, explicit padding
and column-major matrices. Use `matrix_columns` for a `math.Mat4`.
Vertex buffers use their attribute offsets and strides, including the
76-byte glow vertex. Scene vertices use `PackedVertex.new` with a mesh UV
rectangle, a compressed quaternion frame and sRGB color in seven words.

[Layout tests](../pkg/r3d/shading_layout_tests.blood) exercise field offsets against
Naga and Rust layouts. [Mock tests](../pkg/r3d/slang_sources_tests.blood)
exercise pipeline selection, shader uploads and cache reuse without a pack.
[Browser readbacks](examples.md#browser-webgpu) exercise the generated WGSL.

---

## Layer 2b · GPU bindings and shader registration

Declare the package dependency with `allow_ffi: true`. Provide
`sgl.gpu.Driver` when creating resources or registering a shader asset.
`BindingTier.of(device)` selects Extended at 48 sampled textures per
stage. `BindLayouts.new(device)` owns the selected tier's frame, scene,
material, blended and caster layouts. Use `for_material(modifiers)` to
select the plain, wet or detail layout. Detail and wet detail share a
layout. `MAP_BINDINGS` preserves the 19-map order used by material records.

`Samplers.new(device)` creates the shared shadow, environment, linear,
trilinear and nearest samplers. Release both owners exactly once with
`Samplers.release(move samplers)` and `BindLayouts.release(move layouts)`.
Standalone layout constructors and `SamplerKey.new(sampler, anisotropy).create(device)`
return handles the caller releases separately.

Compile [game callbacks](r3d-examples.md#author-a-game-shader) offline.
Slang checks the signatures against the renderer's isolated contract.
The compiler derives resource access and the coat, volume, time, vertex-time
and sun flags from the callback call graph. A vertex resource also needs
a binding for the previous submitted frame.

```blood
let shader = scene.add_shader(color_shader(), [])?
let material = sgl.r3d.SurfaceMaterial.default()
material.shader = .Some(sgl.r3d.MaterialShader {shader, displacement_bound: 0.0})
```

The scene checks the shader kind, ordered input kinds, parameter size and
per-stage device limits. The registry retains the active backend's callback,
its resource metadata and its parameter layout. Use
`scene.replace_shader(shader, next_asset)?` to update existing materials.
Registration failures use the typed `ShaderError` cases.

The [GPU bridge](../pkg/gpu/driver.h) supports 3D uploads, explicit views,
per-axis sampling, ranged bindings, copies and indirect draws.
`VertexLayout.append_attributes` emits a slot for `pipeline_3d`. Render
and compute pipelines accept zero to four layouts. `begin_render_3d`
accepts up to eight colors, optional resolves, independent depth and
stencil operations, and timestamps. A depth-only pass has empty color
slices. Supply 0.0 for reverse-Z depth clear.
