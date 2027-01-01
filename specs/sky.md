# Atmospheric scattering, sky backgrounds and probe filtering

[`sgl.sky`](../pkg/sky/README.md) records work on the caller's encoder. Use one device and queue throughout. Keep borrowed handles alive through submission and release pass owners before the device. Sizes are physical pixels. Zero extents are invalid. Exceeding device limits reports `DeviceLimit`.

## Atmosphere and environment

`SkyPool.new()` and `AerialSkyPass.new()` allocate lazily. `AerialSkyPass.with_storage(gpu)` allocates immediately. Pass caller samplers in `SkySamplers` or leave their handles zero for cached linear-clamp and repeating environment samplers.

`prepare` reserves a slot per distinct input in a recording. The first 32 bytes of the 112-byte sky uniform describe albedo and Rayleigh, Mie and ozone scales. Cameras sharing that prefix reuse 256×128 transmittance and 32×32 multiscattering tables. Height and two directional lights select a 400×200 sky view. Directions describe light travel. Disabled lights contribute zero with a direction to light of +Y. Ground and atmosphere radii are 6,360,000 and 6,460,000 metres. The default sun diameter is 0.009250245 radians.

The first capture and camera cuts compute six diffuse axes and a complete 384×512 CubeUV atlas. Step zero captures six 128² faces. Six single-face steps cover level one, two three-face steps cover level two, and seven full-face steps finish levels three through nine. Each new level or resumed partial level copies the atlas to scratch before filtering. A changed camera sky advances one step per frame and immediately refreshes diffuse axes. `.Probe` finishes outstanding filtering. `.Compile` plans pipelines without advancing the cycle. `map_axes` caches projections by map identity, view and yaw.

After settlement, call `SkyPool.forget_view(view_id)` before retiring a borrowed map view. This drops bindings that reference the view and invalidates its cached diffuse projections.

Custom layers use a stable two-word key and source. A supplied layout and group must be paired. Otherwise the pool owns group 1 with a 32-byte frame and 96-byte parameter buffer. Use a new key for changed code. Call `SkyBackdropPass.evict_layer(key)` on each backdrop pass and `SkyPool.evict_layer(key)` on the pool for retired keys.

## Camera passes

Pair `SkyBackdropFrame.layer_group` with `layer_source: Option<view str>` (default `.None`). The pass borrows source text during encoding. Each cached pipeline owns its source and retains its layouts until eviction or release.

`prepared` and `layer_group` describe the active recording. `AerialSkyPass.encode` writes a 32³ RGBA16Float volume covering 32 km. Its cache compares 96 camera bytes plus the sky uniform. The camera bytes store inverse view, projection scales and offsets, strength and signed eye height. Nonfinite height falls back to one metre.

`SkyBackdropPass.encode` accepts solid color, a prepared procedural slot or a panorama. Optional motion and depth attachments must match color size and sample count. The fullscreen triangle tests equal to reversed-Z zero with read-only depth. Group 0 exposes its 304-byte uniform to vertex and fragment stages and the texture and sampler to the fragment stage. Mode is a uint at offset 288. Motion uses stable clip coordinates with a guarded previous projection.

## Probes and settlement

`ProbePrefilterPass.new` requires a power-of-two edge of at least 64 within device limits. `encode` copies all six source faces, reduces the source mips and filters seven roughness levels. `filtered_cube_view` is lazy. `copy_to` writes the selected six-layer range of a destination cube array.

Settle every participating owner after submission or discard. Only a commit certifies new tables and advances the atlas cycle. A submitted intermediate sample that wrote a single-buffered atlas requires a full capture next time. Discarded aerial or map projections are recorded again. Release camera passes before the pool.
