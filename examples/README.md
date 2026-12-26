# Examples

This directory contains runnable Blood applications demonstrating native (Direct Metal / `tools/wgpu`) and browser (Wasm + WebGPU) integration.

| Directory | Description |
| --- | --- |
| [`examples/host_smoke`](host_smoke/) | Pure-Blood `sgl.host` + `sgl.r3d` native Metal smoke app (headless render + readback + GPU timing check, or interactive `--window`) |
| [`examples/velox`](velox/) | Blood `sgl.velox` consumer with native C offscreen readback (`native.c`), interactive macOS Metal window & Thalassa Sanctum tour (`window.m`, `tour.blood`, `island.blood`), offscreen GPU timestamp benchmark (`benchmark.m`), and browser WebGPU test harness (`index.html`, `web.mjs`) |
| [`examples/thalassa`](thalassa/) | Small Blood launcher (`blood run thalassa`) that builds and opens `out/Thalassa.app` on macOS |

See **[Building & Running Examples](../docs/examples.md)** for full prerequisites, build commands, controls, and benchmark instructions.
