# Source history

The Blood implementation ports [SGL Velox](https://github.com/stevepryde/sgl/tree/6f14b9301ede38def0a5233f28783d2a8f09f22a/crates/sgl-velox)
and its [asset-free examples](https://github.com/stevepryde/sgl/tree/6f14b9301ede38def0a5233f28783d2a8f09f22a/examples/sgl-velox)
under MIT OR Apache-2.0. Shader files are embedded as Blood string constants.
The constructor also takes a queue for static uploads. The existing Naga
validation lives in [tools/wgsl](../../tools/wgsl/).

SGL adapted Steve Pryde's Velox Thalassa renderer at
`3165a95ca57260fffd3559755452ae7ca1cea403` and subsequent depth, centroid,
finite light, bloom, shaft and capture fixes. The weather functions and
example style came from Steve Pryde's MIT-licensed sgl-tech Thalassa Sanctum
at `e54a88d077ed53481c57767fc363ab71a90182237b7dca6ab2026fa2ebb57d97`.
See [the original notice](LICENSE-upstream). The full tour, its assets and
game-specific camera path are separate from the renderer.
