# SGL for Blood

**Steve's Game Library (SGL)** ported to [Blood](https://github.com/anomalyco/blood) — a modular collection of game-building libraries for native platforms and the browser (WebAssembly + WebGPU).

**Should I use SGL?**

SGL is the library I use to build my own games, and it changes whenever those games need it to. You're welcome to fork it or take whatever parts you find useful for your own project. If you find a bug or have an idea, open an issue or share a reproduction.

> **Website:** Learn more about SGL's design and feature set at **[sgl.inspiredjourneys.dev](https://sgl.inspiredjourneys.dev)** *(currently documents the original Rust version of SGL, which this Blood port follows)*.
>
> **Working with an AI coding agent?** Point it to **[`AGENTS.md`](AGENTS.md)** for the workspace map, package/spec matrix, capability rules, and verification commands.

---

## Why SGL?

SGL is a library, not a rigid engine. There is no mandatory ECS, scene editor, or custom scripting language. Your game imports only the packages it needs and retains full ownership of its window or canvas, main loop, device setup, and GPU submission.

- **Composable packages** — pick anything from deterministic fixed-step simulation and 2D/3D physics to a full PBR retained 3D renderer or standalone format parsers.
- **Native and browser targets** — [`sgl.gpu`](pkg/gpu/README.md) exposes one driver interface for Metal 3, Vulkan 1.3, Direct3D 12 and browser WebGPU.
- **Explicit contracts** — every major subsystem ships with a concise behavioral specification in [`specs/`](specs/README.md) covering ownership, determinism, wire formats, and resource lifetimes.
- **Self-contained workspace** — builds with the Blood toolchain pinned in [workspace.blood](workspace.blood) and the [shader tools](docs/getting-started.md#2-slang-shaders) for your target.

---

## Packages

### Rendering

| Package | Directory | Overview | Spec |
| --- | --- | --- | --- |
| `sgl.r3d` | [`pkg/r3d`](pkg/r3d/README.md) | Retained 3D PBR renderer: glTF scenes, skinning, morph targets, multi-view rendering, shadows, GI, reflections, water, fog, capture & readback | [`specs/r3d.md`](specs/r3d.md) |
| `sgl.r2d` | [`pkg/r2d`](pkg/r2d/README.md) | 2D canvas renderer: sprites, Aseprite sheets, text, 2D lights & shadows, immediate-mode UI | [`specs/r2d.md`](specs/r2d.md) |
| `sgl.velox` | [`pkg/velox`](pkg/velox/README.md) | Stylized forward renderer with customizable Slang styles, ocean water, weather and sky | [`specs/velox.md`](specs/velox.md) |
| `sgl.post_fx` | [`pkg/post_fx`](pkg/post_fx/README.md) | Shared DiligentFX temporal middleware for screen-space reflections (SSR), temporal antialiasing (TAA) and blue noise | [`specs/post_fx.md`](specs/post_fx.md) |
| `sgl.display` | [`pkg/display`](pkg/display/README.md) | Exposure, camera effects and display processing | [`specs/display.md`](specs/display.md) |
| `sgl.upscale` | [`pkg/upscale`](pkg/upscale/README.md) | Temporal upscaling with FSR 3 and MetalFX | [`specs/upscale.md`](specs/upscale.md) |
| `sgl.ao` | [`pkg/ao`](pkg/ao/README.md) | Screen-space ambient occlusion and temporal visibility | [`specs/ao.md`](specs/ao.md) |
| `sgl.sky` | [`pkg/sky`](pkg/sky/README.md) | Atmospheric scattering, sky backgrounds and probe filtering | [`specs/sky.md`](specs/sky.md) |
| `sgl.shadows` | [`pkg/shadows`](pkg/shadows/README.md) | Directional cascades and screen-space contact shadows | [`specs/shadows.md`](specs/shadows.md) |
| `sgl.vfx` | [`pkg/vfx`](pkg/vfx/README.md) | GPU particles and ribbon trails with soft depth fade and temporal reactivity | [`specs/vfx.md`](specs/vfx.md) |
| `sgl.fidelity` | [`pkg/fidelity`](pkg/fidelity/README.md) | Standalone AMD FidelityFX FSR 3.1.4 temporal upscaler on Core WebGPU | [`specs/fidelity.md`](specs/fidelity.md) |

`sgl.r3d` uses `sgl.post_fx` for `.Crystal` SSR and `.Taa`, `sgl.upscale` for
MetalFX and FSR 3, and `sgl.display` for camera effects and presentation.
The [standalone GPU example](examples/layer2_smoke/main.blood) combines these
lower-level packages with sky, occlusion and shadow passes.

Both renderers use `caps: []`. For disk access, opt into
[`sgl.r3d.fs`](pkg/r3d_fs/README.md) for scenes and images or
[`sgl.r2d.fs`](pkg/r2d_fs/README.md) for textures, fonts, sheets and PNG output.

### Simulation & Gameplay

| Package | Directory | Overview | Spec |
| --- | --- | --- | --- |
| `sgl.core` | [`pkg/core`](pkg/core/README.md) | Fixed-step clock, canonical BLAKE3 hashing, seeded RNG, 2D grids, frame/sequence animation, client prediction and SGLR replay | [`specs/core.md`](specs/core.md) |
| `sgl.anim` | [`pkg/anim`](pkg/anim/README.md) | CPU skeletal animation, IK, spring bones, motion matching and bipeds | [`specs/anim.md`](specs/anim.md) |
| `sgl.physics` | [`pkg/physics`](pkg/physics/README.md) | Deterministic 2D & 3D collision queries, character movers, 3D triangle/heightfield surfaces and planar vehicle impacts | [`specs/physics.md`](specs/physics.md) |
| `sgl.net` | [`pkg/net`](pkg/net/README.md) | In-memory, simulated, UDP and binary WebSocket transports with server multiplexing | [`specs/netcode.md`](specs/netcode.md) |
| `sgl.input` | [`pkg/input`](pkg/input/README.md) | Gamepad discovery, input events, held state and rumble on desktop and in the browser | [`specs/input.md`](specs/input.md) |

### Audio & Capture

| Package | Directory | Overview | Spec |
| --- | --- | --- | --- |
| `sgl.audio` | [`pkg/audio`](pkg/audio/README.md) | Spatial & binaural (KEMAR HRTF) playback, room reverb, offline stereo rendering, native desktop output and Web Audio | [`specs/audio.md`](specs/audio.md) |
| `sgl.capture` | [`pkg/capture`](pkg/capture/README.md) | Offline RGBA8 video capture to H.264 MP4 via FFmpeg with optional WAV audio muxing | [`specs/capture.md`](specs/capture.md) |

### Standalone Format & Asset Libraries

Pure Blood packages with zero FFI and no host capabilities required — usable on their own or via `sgl.r2d`/`sgl.r3d`:

| Package | Directory | Overview |
| --- | --- | --- |
| `sgl.r3d.asset` | [`pkg/r3d_asset`](pkg/r3d_asset/README.md) | Import glTF scenes, rigs and images from bytes or a caller-provided URI reader |
| `gltf` | [`pkg/gltf`](pkg/gltf/README.md) | glTF 2.0 and GLB v2 parser and typed accessor readers |
| `ktx2` | [`pkg/ktx2`](pkg/ktx2/README.md) | KTX2 container reader, mip levels and bounded Zstandard decoding |
| `bcdec` | [`pkg/bcdec`](pkg/bcdec/README.md) | BC1–BC7 texture block decoder and cropped image output |
| `font` | [`pkg/font`](pkg/font/README.md) | TrueType font outlines, Unicode lookup, kerning and 8-bit antialiased glyph masks |
| `mikktspace` | [`pkg/mikktspace`](pkg/mikktspace/README.md) | Per-corner MikkTSpace tangent frames for indexed triangle lists |

### GPU Interface & Tooling

| Component | Directory | Overview |
| --- | --- | --- |
| `sgl.gpu` | [`pkg/gpu`](pkg/gpu/README.md) | Blood GPU driver service for native hosts and [browser WebGPU](pkg/gpu/web.mjs) |
| `sgl.gpu_mock` | [`pkg/gpu_mock`](pkg/gpu_mock/README.md) | Self-contained, dynamically sized recording GPU driver mock for headless unit tests |
| `sgl.host` | [`pkg/host`](pkg/host/README.md) | Blood-owned main loop with headless rendering or an AppKit, X11 or Win32 window |
| `sgl-metal` | [`tools/metal`](tools/metal/) | Direct Objective-C Metal 3 backend (default on macOS) with precompiled Metal libraries and function constants, HW RT, bindless ray maps & MetalFX |
| `sgl-vulkan` | [`tools/vulkan`](tools/vulkan/) | Vulkan 1.3 with on-demand Slang to SPIR-V on Linux and Windows (MinGW) |
| `sgl-d3d12` | [`tools/d3d12`](tools/d3d12/) | Direct3D 12 with Slang, SPIRV-Cross and DXC on Windows. See [x64 MSVC setup](tools/d3d12/build.ps1) |
| Built-in shaders | [Shader packs for games](docs/getting-started.md#building-a-game) | Blood builds and caches shaders with the game. Mock tests need neither. |
| Slang shaders | [Game shader guide](docs/r3d-examples.md#author-a-game-shader) | Compile custom R3D callbacks and [Velox styles](pkg/velox/README.md) for native and browser targets |

---

## Quick Start

Install **[Blood](https://github.com/anomalyco/blood/releases)** (pinned in [`workspace.blood`](workspace.blood)) and put `blood` on your `PATH`. Check the workspace and run the core tests without a GPU.

```sh
blood pkg fetch
blood check
blood lint
blood test sgl.core
```

All build artifacts from example scripts are written into the git-ignored `out/` directory.

See **[Getting Started](docs/getting-started.md)** for the full workspace tests, native build tools and WebAssembly setup.

---

## Examples

Runnable demos live in [`examples/`](examples/README.md) and are documented step-by-step in **[Building & Running Examples](docs/examples.md)**:

- **[Native host](examples/host_smoke/)** — render and read back a 3D scene or open a window with `--window`.
- **[Headless GPU regressions](examples/gpu_scenarios/README.md)** — check 2D, R3D, Velox, post effects and capture with pixel readbacks. See the [renderer examples](docs/r3d-examples.md) for individual effects.
- **[Motion playback](examples/motion_playback/)** — compile and play locomotion and an action without a GPU.
- **[Velox Native Window](docs/examples.md#velox-interactive-ocean-window)** — interactive ocean and sky on Metal, Vulkan or Direct3D 12 (`scripts/build window`).
- **Velox Offscreen Readback** — native headless GPU readback verification (`scripts/build native`).
- **Browser WebGPU** — build [retained 3D](examples/r3d_web/), [Velox](examples/velox/) and [Feature Lab](examples/feature_lab/web/) together with `scripts/build web`.
- **[Thalassa Sanctum Tour](docs/examples.md#thalassa-sanctum-tour)** — 48-second island tour with score playback (`scripts/build thalassa`) and an offscreen GPU timestamp benchmark (`scripts/build benchmark`).

---

## Documentation

| Guide | Purpose |
| --- | --- |
| **[`docs/`](docs/README.md)** | Documentation hub and navigation |
| **[Getting Started](docs/getting-started.md)** | Toolchains, native/web setup, running tests and consuming packages |
| **[Building & Examples](docs/examples.md)** | Native and WebGPU demos, motion playback, Thalassa tour and GPU benchmark |
| **[Architecture](docs/architecture.md)** | Package layering, GPU ownership model, shader validation and platform status |
| **[R3D Pipeline Internals](docs/r3d-pipeline.md)** | Deep-dive reference for `sgl.r3d` internal layers (shading, registries, BVH rays, render stages) |
| **[Specifications](specs/README.md)** | Behavioral contracts, invariants and wire formats for every subsystem |
| **[Agent Guide](AGENTS.md)** | Fast-path reference for AI coding agents working with or inside this repository |

---

## License & Notices

First-party SGL source code is dual-licensed under your choice of the **[MIT License](LICENSE-MIT)** or the **[Apache License, Version 2.0](LICENSE-APACHE)**. See [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.txt`](THIRD_PARTY_NOTICES.txt) for third-party attributions and bundled notices. For a game release, [generate notices for your packages and target](docs/licensing.md). The [workspace snapshot](DISTRIBUTION_NOTICES.txt) uses the web target.
