# Examples

This directory contains runnable Blood applications demonstrating native (`wgpu-native` / Metal) and browser (Wasm + WebGPU) integration.

| Directory | Description |
| --- | --- |
| [`examples/velox`](velox/) | Blood `sgl.velox` consumer with native C offscreen readback (`native.c`), interactive macOS Metal window & Thalassa Sanctum tour (`window.m`, `tour.blood`, `island.blood`), offscreen GPU timestamp benchmark (`benchmark.m`), and browser WebGPU test harness (`index.html`, `web.mjs`) |
| [`examples/thalassa`](thalassa/) | Small Blood launcher (`blood run thalassa`) that builds and opens `out/Thalassa.app` on macOS |

See **[Building & Running Examples](../docs/examples.md)** for full prerequisites, build commands, controls, and benchmark instructions.
