# Examples

See [Building & Running Examples](../docs/examples.md) for prerequisites, commands and controls.

| Directory | Description |
| --- | --- |
| [`examples/host_smoke`](host_smoke/) | Blood-owned native loop with headless readback or `--window` on macOS, Linux and Windows |
| [`examples/gpu_scenarios`](gpu_scenarios/) | Headless renderer regressions with [worked examples](../docs/r3d-examples.md) and pixel comparisons |
| [`examples/lighting`](lighting/) | Five-route (272-frame) dynamic GI and lighting regression suite with CPU ray-integral oracles and `--timing` |
| [`examples/dynamic_gi`](dynamic_gi/) | Cornell-style dynamic diffuse GI room with live colour bleed, `--stripe`, `--timing` and `--counters` |
| [`examples/feature_lab`](feature_lab/) | Interactive Wasm32 WebGPU courtyard with 10 camera presets and live GI, AO, reflection, water, fog, bloom, shadow and toon toggles |
| [`examples/feature_lab_native`](feature_lab_native/) | Native desktop window and headless `--still` runner for the SGL3D Feature Lab |
| [`examples/r3d_web`](r3d_web/) | WebGPU pipeline planning, scene updates and colour and depth readback across three frames |
| [`examples/motion_playback`](motion_playback/) | [`sgl.anim`](../pkg/anim/README.md) plays locomotion and actions from the [offline motion compiler](../scripts/motion_compiler/README.md) on the CPU |
| [`examples/velox`](velox/) | Blood `sgl.velox` consumer with native C offscreen readback (`native.c`), interactive macOS Metal window & Thalassa Sanctum tour (`window.m`, `tour.blood`, `island.blood`), offscreen GPU timestamp benchmark (`benchmark.m`), and browser WebGPU test harness (`index.html`, `web.mjs`) |
| [`examples/thalassa`](thalassa/) | Small Blood launcher (`blood run thalassa`) that builds and opens `out/Thalassa.app` on macOS |
