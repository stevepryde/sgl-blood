# Source history

The Blood implementation ports [SGL Velox](https://github.com/stevepryde/sgl/tree/6f14b9301ede38def0a5233f28783d2a8f09f22a/crates/sgl-velox)
and its [examples, including Thalassa](https://github.com/stevepryde/sgl/tree/6f14b9301ede38def0a5233f28783d2a8f09f22a/examples/sgl-velox)
under MIT OR Apache-2.0. The constructor also takes a queue for static uploads.
The [style compiler](../../tools/shader_tool/velox.blood) checks the ported Slang
callbacks and builds target modules for the host shader pack.

SGL adapted Steve Pryde's Velox Thalassa renderer at
`3165a95ca57260fffd3559755452ae7ca1cea403` and subsequent depth, centroid,
finite light, bloom, shaft and capture fixes. The weather functions and
example style came from Steve Pryde's MIT-licensed sgl-tech Thalassa Sanctum
at `e54a88d077ed53481c57767fc363ab71a90182237b7dca6ab2026fa2ebb57d97`.
See [the original notice](LICENSE-upstream). The [tour example](../../examples/velox/island.blood)
owns the scene, camera, particles and host. The original models and score
are supplied separately. See the [Thalassa notice](../../examples/velox/LICENSE-Thalassa).
