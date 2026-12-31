# Documentation

Documentation in `sgl-blood` is organized into four layers so you can jump directly to what you need:

1. **Guides (`docs/`)** — Setup, building examples, architecture, and deep-dive references.
2. **Specifications ([`specs/`](../specs/README.md))** — Concise behavioral contracts for each subsystem (ownership, determinism, wire formats, and limits).
3. **Package READMEs (`pkg/*/README.md`)** — Focused API quickstarts and usage notes next to each package's code.
4. **Agent Guide ([`AGENTS.md`](../AGENTS.md))** — Fast-path orientation, package/capability matrix, and conventions for AI coding agents.

For conceptual documentation and background on SGL's design, also see **[sgl.inspiredjourneys.dev](https://sgl.inspiredjourneys.dev)** *(currently documents the original Rust version of SGL)*.

---

## Guides in This Directory

| Document | Contents |
| --- | --- |
| **[Getting Started](getting-started.md)** | Installing Blood 0.0.29, running workspace checks/tests, native & Wasm toolchains, and adding SGL packages to a game |
| **[Shipping licence notices](licensing.md)** | Generate package and SDK notices for a game and refresh source attributions |
| **[Building & Examples](examples.md)** | Native 3D rendering, motion playback, both WebGPU examples, Velox, Thalassa and the GPU benchmark |
| **[R3D Examples](r3d-examples.md)** | Run headless GPU regressions, generate shaders and debug rendering |
| **[Architecture](architecture.md)** | Package dependency layering, host ownership model, `sgl.gpu` native/browser/mock adapters, Slang compilation, and platform support status |
| **[R3D Pipeline Internals](r3d-pipeline.md)** | Low-level reference for `sgl.r3d` Layers 2a–5c: shader composition, bindings, registries, portable BVH rays, view caches, and individual render stages |

---

## Other Entry Points

- **[Project Overview](../README.md)** — Human-facing introduction and package catalog
- **[Specifications Index](../specs/README.md)** — All 12 subsystem contracts
- **[Examples Overview](../examples/README.md)** — Summary of the example apps in `examples/`
- **[Character animation](../pkg/anim/README.md)** — Rigs, poses, IK, spring bones, motion matching and bipeds in `sgl.anim`
- **[Motion Compiler](../scripts/motion_compiler/README.md)** — Compile local GLB and BVH clips for playback in Blood
- **[R3D game shaders](r3d-examples.md#author-a-game-shader)** and **[custom trace stages](r3d-trace.md)** — compile Slang for desktop and WebGPU
- **[Licensing](../LICENSE)** & **[Third-Party Notices](../THIRD_PARTY_NOTICES.txt)** — Dual MIT/Apache-2.0 license and upstream attributions
