# Layer 5a · Geometry and lighting stages

Create one set of stages per view. The caller owns the encoder, scene,
`FrameViews`, `ViewTargets`, `ViewBindings` and `GeometryPipelines`. Each
stage owns its compute pipelines, cached groups and intermediate targets.
Pass output views or buffers to the next operation through the frame
bindings. No stage calls another stage.

- Begin the scene frame and resolve `EffectiveConfig`. If using voxel GI,
  pass the placement from `DynamicGiStage.placement` to `FrameContext.prepare`.
  `PrepareStage.frame` sets ray time, visibility and consumers, prepares
  the scene, dispatches particle emission and simulation, and fills
  `FrameViews`. Use `PrepareStage.encode` alone for scene preparation
  without the view lists. Each path prepares the scene once.
- `DeformStage.encode` applies skin and morph work to the geometry pool.
  `MipChainsStage.encode` downsamples matching textures in groups of four
  or singly. Use `refresh` for procedural emission alone. The broader
  `Scene.encode_ray_updates` already includes that refresh.
- `CullStage.encode` writes indirect draws for instances, sections and
  scatter using the prepared frame context. Use `encode_casters` for each
  cascade before rendering it. For camera occlusion,
  draw early depth, call `build_depth` to reduce reverse-Z depth into
  Hi-Z, then cull and draw the late list. `LightCullingStage.encode`
  refines the camera cluster lists with tile depth or a sky fallback.
- Each camera and mirror owns a `DirectionalShadowsStage`. Its depth
  array grows on demand for one to four cascades at the selected
  resolution. Submitted samples reuse unjittered cascades. The renderer
  keeps a separate stage for probes at the largest capture resolution
  and layer count requested. It fits each split to the allocated size.
  All six faces share one stabilized projection per split. Cache keys
  distinguish static bakes from live captures. An interrupted capture
  invalidates partial depth. `encode` draws indirect and indexed casters.
  `contact` takes a projected
  light and a short, medium or long reach. For portable ray shadows,
  pass the shadowed sun index and eligible local light IDs in priority
  order to `assign`. Pass its table to `traced` for tracing, tile
  classification, temporal filtering and full-resolution upsampling.
- The renderer owns a `LocalShadowPool` for the current scene. Reachable
  cameras with matching visibility, time and map inputs share the
  largest requested atlas across their frustums and visible mirrors.
  Sun inputs must also match when a custom surface reads the sun.
  The first camera supplies the eye for distance-faded scatter. Empty
  groups bind a one-pixel depth array. Active groups cache static depth
  and copy changed tiles before adding moving casters.
  A live probe reads a matching camera slot when it meets the requested
  resolution and covers every light reaching the requested faces.
  Otherwise it records into a separate
  slot. Static bakes use a single depth texture per slot. Each writer
  has its own upload buffers because queue writes precede submission.
  Only committed recordings publish local cache keys. Planning or discarding
  another scene restores the previous pool and capture stage.
- `OpaqueStage.encode` records reverse-Z depth, G-buffer, lighting or
  fused MRT passes. Request `.Depth` for each culling phase and `.Fused`
  once for lighting. When the device attachment budget requires a split,
  these calls draw the G-buffer (with a separate anisotropy pass if needed)
  and lighting respectively. Lighting and fused passes draw the backdrop.
  `ambient_occlusion` returns the packed visibility and bent normal view
  after depth reduction, [XeGTAO](../pkg/r3d/LICENSE-xegtao.txt) and temporal
  denoising. `project_water` returns the receiving material when caustics
  are active. Use `lighting` to bind masks and the optional water volume.
- The renderer's `SceneSkyPool` allocates Bruneton tables on the first
  procedural sky. Cameras with the same atmosphere share transmittance and
  multiscattering. Each distinct sky uniform and custom layer input in one
  recording gets its own sky view, uniform buffers, diffuse axes and GGX
  atlas. Queue writes precede submission, so only the filter scratch and
  constant step buffers are shared across different skies. Environment
  maps project axes separately by map, filtered view and yaw.
- A new sky or camera cut records all 16 atlas steps. Later edits capture
  the sharp faces and advance one filter step per frame. A probe borrows
  the input camera's sky, finishing any outstanding filtering in place.
  Planning and discarded frames never advance the cycle. Switching scenes
  saves the submitted pool until the new scene commits.
- Mirrors use the parent camera's sky radius for the horizon and sun
  discs. Direct sunlight and shadow selection use the actual camera,
  reflected eye or probe centre.
  Each perspective camera with atmosphere enabled and a positive aerial
  strength uses a lazy `AerialSkyStage` for its own unjittered rays. A
  mirror uses its reflected view, cropped projection and signed eye height
  above the atmosphere's ground. The march clamps individual samples at
  ground level so a virtual eye below ground preserves the altitude of
  the air beyond the mirror. Probes have no aerial volume.
- `ProbePrefilterStage.encode` builds the source mip chain for a completed
  cube capture and filters seven roughness levels with GGX. `copy_to`
  takes the destination cube index and array capacity in cubes. It writes
  all six faces of each level to the array.
- `DynamicGiStage.encode` rebuilds newly exposed or edited clipmap bricks,
  culls sections, voxelizes triangles and resolves directional surfaces.
  It injects direct light and filters the radiance atlas, with propagation
  above Low quality. Use `atlas()` as the cone tracing input.

## Voxel clipmap & cone-tracing invariants

When modifying `Voxelize.slang` or `VoxelCones.slang`, preserve these geometric invariants:

- **8-cell brick snapping (`VOXEL_BRICK = 8`):** Cascade origins snap to `8 * cell`. The nearest snap is at most four cells from the eye per axis. Hysteresis and staggered updates may hold a previous origin only while the eye remains less than six cells from its centre on that axis. Never treat `0.5 * n * cell` from `eye` as the cascade bound (which clamps border texels and pops across brick snaps), and avoid unconditionally subtracting `4 * cell` from `0.5 * n` (which evicts `.Low` `n = 32` rays early). Bound cascade reach with the triangle-inequality radius `|p - eye| + |eye - center|` plus lifted sample clearance and `0.5 * pitch` trilinear support: it stays strictly inside `[0.5, side - 0.5]`, is $C^0$-continuous across brick snaps, and preserves full centered reach.
- **3D space-diagonal step suprema:** Euclidean stepping (`dist += s * step_pitch`) inside $L_\infty$ clipmap cubes takes up to $\sqrt{3}\times$ as many steps along 3D space diagonals as along axis-aligned chords when empty-brick skipping is blocked. Size cone loop caps from the 3D space-diagonal global supremum across the widest preset (e.g. `576` steps for `.High` `48³ × 4` at `s = 0.35`), not 1D or 2D chords.
- **1-cell signed sheets, concave corners, and half-space clearance:** Single-sided geometry is a 1-texel impulse in its signed face channel. Hardware 3D trilinear smears a 1-cell wall into a 2-cell axial tent (critical step size $s^* = (4/75)^{1/3} \approx 0.376$ for $\le 1\%$ worst-case phase leak on solid walls) and dilutes 2-way/3-way concave corners to `0.50` / `0.375` peak opacity unless axial coverage is restored where tent peaks cannot align. Coarse-mip self-occlusion clearance (`1.5 * pitch`) also requires confining cone diameter to the receiver half-space so broad mips do not lift samples past nearby walls or ceilings.
- **Falsifiable zero-skip tests:** Regression tests for voxel loop caps must place occupancy rails so every `8³` macro-brick along the ray is occupied in *every* traversed cascade (a rail whose transverse skew exceeds `8 * cell` leaves diagonal bricks empty, allowing `glossy_skip` to fire and false-pass an insufficient cap).

Call `settle` on stages and view history with the submission outcome.
`PrepareStage.settle(mut scene, finished)` finishes or discards the scene
attempt. A failed attempt leaves the previous particle state, temporal
history and GI atlas available for retry. Release each owner when done.

The shader pack supplies precision and trace variants.
The stage tests use [`sgl.gpu_mock`](../pkg/gpu_mock/README.md) to inspect recorded commands,
resource bindings, retries, allocation failures and handle lifetimes.
