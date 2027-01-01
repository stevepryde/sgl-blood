# sgl.gpu_mock

Test-only recording implementation of the [`sgl.gpu.Driver`](../gpu/README.md) extern service.

Blood `0.0.30` extern services cannot be supplied by pure Blood code, so GPU-dependent packages (`sgl.r2d`, `sgl.r3d`, `sgl.post_fx`, and `sgl.fidelity`) link `sgl.gpu_mock` via `test_deps` to run headless tests without a real GPU or windowing system.

- [`record.blood`](record.blood) declares the `sgl.gpu_mock.Record` extern service and inspection structs (`Upload`, `Pass`, `Pass3D`, `Draw`, `Dispatch`, `CopyRegion`, `Clear`).
- [`record.c`](record.c) implements both the `sgl_*` GPU driver symbols and `record_*` inspection/fault-injection entry points, allowing tests to verify recorded render passes, bindings, draws, compute dispatches, texture/buffer copies, device limits, allocation failures, and handle lifetimes. It is self-contained (no `../` includes outside `pkg/gpu_mock`, so external repos can link it cleanly from Blood's isolated package cache) and grows its object, pass, draw, dispatch, copy, and clear tables dynamically for full 3D scenes.

Built-in shader lookups return the key as a stand-in. Recording exercises
pipeline creation, caching and lifetimes without shader files, a network
connection or an SDK. Use the [GPU scenarios](../../docs/r3d-examples.md)
to test shader execution and readbacks.

Do not add `sgl.gpu_mock` to production `deps`; link [`sgl.gpu`](../gpu/README.md) with a [native](../host/README.md) or browser WebGPU host instead.
