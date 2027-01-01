# sgl.shaders

Use the [Slang headers](slang/sgl/) in custom GPU programs. They cover BRDFs,
stylized lighting, specular filtering, shadow and atmosphere sampling, packing,
color conversion, texture dimensions and fullscreen triangles. The
[shader contract](../../specs/shaders.md) specifies the conventions and math.

Build the tool at the repository root and generate a Blood module.

```sh
(cd tools/shader_tool && blood build shaders.main -o ../../out/sgl-shaders)
out/sgl-shaders compile examples/display_smoke/scene.slang --namespace display_smoke --name SCENE -o examples/display_smoke/scene_generated.blood
```

Use `#include <sgl/brdf.slang>` for the standard library. Quoted includes
search the current file's directory first. Both forms search each `-I DIR`
in order, then the standard library. Use `-D NAME=VALUE` for definitions,
`--entry NAME` to select specific stages and `--public` to export the constant.
Use explicit `ConstantBuffer<T>` parameters for uniforms.

The default matrix layout is column-major. Use `--row-major` for row-major
programs. The packing helpers handle both layouts with the same uploaded
column data. The compiler checks WGSL, Metal and SPIR-V. Add a dependency on
`sgl.shaders` with `allow_ffi: true` and call `SCENE.compile(device)`. A
nonzero handle belongs to the caller. Release it with
`sgl.gpu.Driver.release(sgl.gpu.SHADER, handle)`.

See [display_smoke](../../examples/display_smoke/) for an end-to-end example.
