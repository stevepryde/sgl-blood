# SGL

Use the [workspace toolchain](workspace.blood). Write tools and tests in Blood. Read only the relevant [spec](specs/README.md), [guide](docs/README.md) or [platform commands](docs/agent-reference.md).

State the model, invariants and falsifiable prediction first. Trace ports end to end. Revisit contradictory evidence. Remove experiments and verify isolated and real workloads. Implement settled designs directly with a 3–6 item contract. For design gates, handoffs, multi-item changes and nontrivial implementation, follow the mandatory [review rules](docs/engineering-review.md).

## Invariants

- Host owns windows, devices, queues and submission. Never fabricate, mix or reuse dead GPU handles. Zero denotes absence. Release linear owners before dependencies, including on failure.
- Settle once after submission. Discard abandoned attempts. Zero steady-state heap allocations or GPU resource creation. Reuse upload and binding storage. Measure [motion and first use](docs/r3d-pipeline.md#frame-cost-and-invalidation).
- Metal fast math can round reciprocals differently. Compare divided floats with scale-aware tolerance.
- Keep Slang, native drivers, `pkg/gpu/driver.h`, WebGPU, GPU mocks and Blood callers ABI-compatible. Repack affected shaders. Exercise native scenarios and WebGPU readbacks.
- Preserve package licenses and provenance. Register copied code in `licenses/upstreams.json` and regenerate notices via `tools/notices`.

## Core verification commands

```sh
blood pkg fetch
blood check && blood lint
BLOOD_CC="$PWD/scripts/sgl-cc" blood test
```
