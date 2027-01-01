# sgl.ao

Screen-space ambient occlusion and temporal visibility for a caller-owned GPU and command encoder.

Create one `AmbientOcclusionPass` per view. Set `AoFrame` to the camera's reversed depth, packed world normals, UV motion, current projection and view. Feed the returned visibility view to lighting. Use `<sgl/ambient_visibility.slang>` for decoding.

The pass uses Intel [XeGTAO](LICENSE-xegtao.txt) with FP32 evaluation and bent normals. [DiligentFX](LICENSE-diligent.txt) and [Wicked Engine](LICENSE-wicked.txt) inform reconstruction and temporal filtering. [Bevy](LICENSE-bevy.txt) supplies the octahedral packing convention.

Declare `Dep { name: "sgl.ao", allow_ffi: true }` and provide `sgl.gpu.Driver`. WebGPU applications load `ao.shaders.gz`. Native builds use the [shader pack](../../docs/getting-started.md#building-a-game).

See the [API contract](../../specs/ao.md) and [headless example](../../examples/layer2_smoke/main.blood).
