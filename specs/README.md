# Specifications

Each file in `specs/` defines the governing behavioral contract for its corresponding SGL package: ownership rules, frame lifecycles, numeric and determinism guarantees, wire formats, resource limits, and acceptance criteria.

| Specification | Package | Scope |
| --- | --- | --- |
| [core.md](core.md) | [`sgl.core`](../pkg/core/README.md) | Fixed-step clock, canonical BLAKE3 hashing, RNG, grids, animation, prediction and SGLR v1 replay |
| [anim.md](anim.md) | [`sgl.anim`](../pkg/anim/README.md) | Rigs, poses, IK, spring simulation, motion matching, bipeds and SGMT v1 actions |
| [netcode.md](netcode.md) | [`sgl.net`](../pkg/net/README.md) | Delivery lanes, wire formats, backpressure, session lifecycle and transports |
| [physics.md](physics.md) | [`sgl.physics`](../pkg/physics/README.md) | 2D/3D collision queries, character movers, surfaces, planar vehicles and determinism |
| [input.md](input.md) | [`sgl.input`](../pkg/input/README.md) | Gamepad mapping, connection lifetime, focus behavior and haptics |
| [audio.md](audio.md) | [`sgl.audio`](../pkg/audio/README.md) | Clocks, clip lifetimes, spatial/binaural mixing, room reverb and playback |
| [capture.md](capture.md) | [`sgl.capture`](../pkg/capture/README.md) | Frame layout, FFmpeg encoder lifecycle and audio muxing |
| [r2d.md](r2d.md) | [`sgl.r2d`](../pkg/r2d/README.md), [`sgl.r2d.fs`](../pkg/r2d_fs/README.md) | 2D canvas rendering, textures, text, lighting, shadows, UI, disk helpers and capture |
| [shaders.md](shaders.md) | [`sgl.shaders`](../pkg/shaders/README.md) | Slang math, layouts, includes and compilation |
| [display.md](display.md) | [`sgl.display`](../pkg/display/README.md) | Standalone camera and presentation passes |
| [r3d.md](r3d.md) | [`sgl.r3d`](../pkg/r3d/README.md), [`sgl.r3d.asset`](../pkg/r3d_asset/README.md), [`sgl.r3d.fs`](../pkg/r3d_fs/README.md) | Retained 3D frame lifecycle, CPU asset import, `.Fs` loaders, multi-view ordering, probes, capture, readback and platform limits |
| [post_fx.md](post_fx.md) | [`sgl.post_fx`](../pkg/post_fx/README.md) | Shared DiligentFX temporal middleware for SSR and TAA, camera layout, history and blue noise |
| [upscale.md](upscale.md) | [`sgl.upscale`](../pkg/upscale/README.md) | Temporal upscaling with FSR 3 and MetalFX |
| [ao.md](ao.md) | [`sgl.ao`](../pkg/ao/README.md) | Screen-space ambient occlusion and temporal visibility |
| [sky.md](sky.md) | [`sgl.sky`](../pkg/sky/README.md) | Atmospheric scattering, sky backgrounds and probe filtering |
| [shadows.md](shadows.md) | [`sgl.shadows`](../pkg/shadows/README.md) | Directional cascades and screen-space contact shadows |
| [vfx.md](vfx.md) | [`sgl.vfx`](../pkg/vfx/README.md) | Particle simulation, ribbon trails, origin rebasing and settlement |
| [fidelity.md](fidelity.md) | [`sgl.fidelity`](../pkg/fidelity/README.md) | Standalone AMD FSR 3.1.4 temporal upscaler inputs, history, shared views and dispatch |
| [velox.md](velox.md) | [`sgl.velox`](../pkg/velox/README.md) | Velox renderer behavior, custom styles and ownership contract |

For `.Crystal` SSR and `.Taa` in `sgl.r3d`, use the [shared frame contract](post_fx.md).
For auto exposure, bloom, local exposure, tone mapping, SMAA, FSR 1, depth of
field and motion blur, see [display.md](display.md); for MetalFX and FSR 3
upscaling, see [upscale.md](upscale.md); for Velvet SSR and how `sgl.r3d`
composes these stages, see the [renderer’s pipeline guide](../docs/r3d-pipeline.md).
