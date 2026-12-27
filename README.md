# SGL for Blood

**Steve's Game Library (SGL)** ported to [Blood](https://github.com/anomalyco/blood) — a modular collection of game-building libraries for native platforms and the browser (WebAssembly + WebGPU).

> **Website:** Learn more about SGL's design and feature set at **[sgl.inspiredjourneys.dev](https://sgl.inspiredjourneys.dev)** *(currently documents the original Rust version of SGL, which this Blood port follows)*.
>
> **Working with an AI coding agent?** Point it to **[`AGENTS.md`](AGENTS.md)** for the workspace map, package/spec matrix, capability rules, and verification commands.

---

## Why SGL?

SGL is a library, not a rigid engine. There is no mandatory ECS, scene editor, or custom scripting language. Your game imports only the packages it needs and retains full ownership of its window or canvas, main loop, device setup, and GPU submission.

- **Composable packages** — pick anything from deterministic fixed-step simulation and 2D/3D physics to a full PBR retained 3D renderer or standalone format parsers.
- **Native and browser targets** — built on a thin WebGPU-shaped GPU driver interface ([`sgl.gpu`](pkg/gpu/README.md)) backed by Direct Metal 3 on macOS, Rust `wgpu 30` (`tools/wgpu`), and browser WebGPU (`pkg/gpu/web.mjs`).
- **Explicit contracts** — every major subsystem ships with a concise behavioral specification in [`specs/`](specs/README.md) covering ownership, determinism, wire formats, and resource lifetimes.
- **Self-contained workspace** — builds independently with Blood `0.0.25`; no Rust SGL checkout is required.

---

## Packages

### Rendering

| Package | Directory | Overview | Spec |
| --- | --- | --- | --- |
| `sgl.r3d` | [`pkg/r3d`](pkg/r3d/README.md) | Retained 3D PBR renderer: glTF scenes, animation, IK, spring bones, motion matching, bipeds, multi-view rendering, shadows, GI, reflections, water, fog, capture & readback | [`specs/r3d.md`](specs/r3d.md) |
| `sgl.r2d` | [`pkg/r2d`](pkg/r2d/README.md) | 2D canvas renderer: sprites, Aseprite sheets, text, 2D lights & shadows, immediate-mode UI | [`specs/r2d.md`](specs/r2d.md) |
| `sgl.velox` | [`pkg/velox`](pkg/velox/README.md) | Stylized forward renderer with customizable WGSL styles, ocean water, weather and sky | [`specs/velox.md`](specs/velox.md) |
| `sgl.post_fx` | [`pkg/post_fx`](pkg/post_fx/README.md) | Shared post-processing context, blue noise, screen-space reflections (SSR) and temporal antialiasing (TAA) | [`specs/post_fx.md`](specs/post_fx.md) |
| `fidelity` | [`pkg/fidelity`](pkg/fidelity/README.md) | Standalone AMD FidelityFX FSR 3.1.4 temporal upscaling on Core WebGPU | [`specs/fidelity.md`](specs/fidelity.md) |

### Simulation & Gameplay

| Package | Directory | Overview | Spec |
| --- | --- | --- | --- |
| `sgl.core` | [`pkg/core`](pkg/core/README.md) | Fixed-step clock, canonical BLAKE3 hashing, seeded RNG, 2D grids, frame/sequence animation, client prediction and SGLR replay | [`specs/core.md`](specs/core.md) |
| `sgl.physics` | [`pkg/physics`](pkg/physics/README.md) | Deterministic 2D & 3D collision queries, character movers, 3D triangle/heightfield surfaces and planar vehicle impacts | [`specs/physics.md`](specs/physics.md) |
| `sgl.net` | [`pkg/net`](pkg/net/README.md) | In-memory, simulated, UDP and binary WebSocket transports with server multiplexing | [`specs/netcode.md`](specs/netcode.md) |
| `sgl.input` | [`pkg/input`](pkg/input/README.md) | Gamepad discovery, input events, held state and rumble (macOS & browser) | [`specs/input.md`](specs/input.md) |

### Audio & Capture

| Package | Directory | Overview | Spec |
| --- | --- | --- | --- |
| `sgl.audio` | [`pkg/audio`](pkg/audio/README.md) | Spatial & binaural (KEMAR HRTF) playback, room reverb, offline stereo rendering, macOS output and Web Audio | [`specs/audio.md`](specs/audio.md) |
| `sgl.capture` | [`pkg/capture`](pkg/capture/README.md) | Offline RGBA8 video capture to H.264 MP4 via FFmpeg with optional WAV audio muxing | [`specs/capture.md`](specs/capture.md) |

### Standalone Format & Asset Libraries

Pure Blood packages with zero FFI and no host capabilities required — usable on their own or via `sgl.r2d`/`sgl.r3d`:

| Package | Directory | Overview |
| --- | --- | --- |
| `gltf` | [`pkg/gltf`](pkg/gltf/README.md) | glTF 2.0 and GLB v2 parser and typed accessor readers |
| `ktx2` | [`pkg/ktx2`](pkg/ktx2/README.md) | KTX2 container reader, mip levels and bounded Zstandard decoding |
| `bcdec` | [`pkg/bcdec`](pkg/bcdec/README.md) | BC1–BC7 texture block decoder and cropped image output |
| `font` | [`pkg/font`](pkg/font/README.md) | TrueType font outlines, Unicode lookup, kerning and 8-bit antialiased glyph masks |
| `mikktspace` | [`pkg/mikktspace`](pkg/mikktspace/README.md) | Per-corner MikkTSpace tangent frames for indexed triangle lists |

### GPU Interface & Tooling

| Component | Directory | Overview |
| --- | --- | --- |
| `sgl.gpu` | [`pkg/gpu`](pkg/gpu/README.md) | Blood GPU driver service with Direct Metal 3 (`tools/metal`), Rust `wgpu 30` (`tools/wgpu`), and browser WebGPU (`web.mjs`) backends |
| `sgl.gpu_mock` | [`pkg/gpu_mock`](pkg/gpu_mock/README.md) | Self-contained, dynamically sized recording GPU driver mock for headless unit tests |
| `sgl.host` | [`pkg/host`](pkg/host/README.md) | Pull-based macOS Metal/AppKit window + headless GPU & 4-slot timing host (lets Blood `main` own the loop directly) |
| `sgl-metal` | [`tools/metal`](tools/metal/) | Direct Objective-C Metal 3 backend (default on macOS) with offline Slang MSL 3.1 shaders, HW RT, bindless ray maps & MetalFX |
| `sgl-wgpu` | [`tools/wgpu`](tools/wgpu/README.md) | Rust `wgpu 30` native GPU backend (non-macOS or `SGL_BACKEND=wgpu` on macOS) |
| `sgl-wgsl` | [`tools/wgsl`](tools/wgsl/README.md) | Small Rust/Naga library used to validate custom game WGSL shaders |

---

## Quick Start

Install **[Blood 0.0.25](https://github.com/anomalyco/blood/releases/tag/v0.0.25)** (pinned in [`workspace.blood`](workspace.blood)) and put `blood` on your `PATH`, then verify the workspace:

```sh
blood check
blood lint
blood test
```

All build artifacts from example scripts are written into the git-ignored `out/` directory.

For full setup instructions — including native Direct Metal / `tools/wgpu` builds, Rust/Cargo for the WGSL validator, and WebAssembly/WebGPU browser builds — see **[Getting Started](docs/getting-started.md)**.

---

## Examples

Runnable demos live in [`examples/`](examples/README.md) and are documented step-by-step in **[Building & Running Examples](docs/examples.md)**:

- **Velox Native Window (macOS)** — interactive ocean and sky rendered directly to Metal (`scripts/build window && open out/Velox.app`).
- **Velox Offscreen Readback** — native headless GPU readback verification (`scripts/build native`).
- **Velox Browser WebGPU** — Wasm + WebGPU demo with reflection and resize checks (`scripts/build web`).
- **Thalassa Sanctum Tour (macOS)** — 48-second looping island tour with vegetation, particles, score playback (`blood run thalassa`), and an offscreen GPU timestamp benchmark (`scripts/build benchmark`).

---

## Documentation

| Guide | Purpose |
| --- | --- |
| **[`docs/`](docs/README.md)** | Documentation hub and navigation |
| **[Getting Started](docs/getting-started.md)** | Toolchains, native/web setup, running tests and consuming packages |
| **[Building & Examples](docs/examples.md)** | Running the Velox native/browser demos, Thalassa tour and GPU benchmark |
| **[Architecture](docs/architecture.md)** | Package layering, GPU ownership model, shader validation and platform status |
| **[R3D Pipeline Internals](docs/r3d-pipeline.md)** | Deep-dive reference for `sgl.r3d` internal layers (shading, registries, BVH rays, render stages) |
| **[Specifications](specs/README.md)** | Behavioral contracts, invariants and wire formats for every subsystem |
| **[Agent Guide](AGENTS.md)** | Fast-path reference for AI coding agents working with or inside this repository |

---

## License & Notices

First-party SGL source code is dual-licensed under your choice of the **[MIT License](LICENSE-MIT)** or the **[Apache License, Version 2.0](LICENSE-APACHE)**. See [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.txt`](THIRD_PARTY_NOTICES.txt) for third-party attributions and bundled notices.
