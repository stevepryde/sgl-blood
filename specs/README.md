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
| [r3d.md](r3d.md) | [`sgl.r3d`](../pkg/r3d/README.md), [`sgl.r3d.asset`](../pkg/r3d_asset/README.md), [`sgl.r3d.fs`](../pkg/r3d_fs/README.md) | Retained 3D frame lifecycle, CPU asset import, `.Fs` loaders, multi-view ordering, probes, capture, readback and platform limits |
| [post_fx.md](post_fx.md) | [`sgl.post_fx`](../pkg/post_fx/README.md) | Camera layout, frame continuity, SSR and TAA history inputs |
| [fidelity.md](fidelity.md) | [`fidelity`](../pkg/fidelity/README.md) | FSR 3.1.4 upscaler inputs, temporal history, shared views and dispatch |
| [velox.md](velox.md) | [`sgl.velox`](../pkg/velox/README.md) | Velox renderer behavior, custom styles and ownership contract |
