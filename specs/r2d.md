# 2D canvas

[sgl.r2d](../pkg/r2d/README.md) records into a host-owned encoder through
[sgl.gpu](../pkg/gpu/README.md). It borrows one device and queue for its
lifetime. Supply a single-sample RGBA8 or BGRA8 UNORM or sRGB view matching
the constructor. Submit each frame before preparing the next one, since queue
writes update shared vertex and uniform buffers. Release the linear renderer
once, before its device. Standalone sprite and light passes also own their handles.

## Asset sources

`sgl.r2d` declares `caps: []`. Decode images, fonts and sheets from bytes.
A bundle reads only its own entries and resolves sibling PNGs relative to
the sheet. Missing entries fail without falling back to disk.
[`sgl.r2d.fs`](../pkg/r2d_fs/README.md) requires `.Fs` for file loading
and saving. Both paths reuse cached texture handles and insert a texture
only after decoding succeeds.

## Texture identity and updates

Use one asset table per renderer. Handles identify stable slots in that table.
Uploads take straight RGBA8 rows. Empty images, dimensions over the device
limit and incorrect byte lengths fail before changing any placement.
An upload adds a missing diffuse or replaces an existing one. A replacement
returns false for an unknown handle and updates registered diffuse and normal
roles otherwise; light cookies are uploaded separately via `upload_light_cookie`.

Both sides up to 384 pixels use a shared 1024 × 1024 shelf-packed page with
one pixel between entries. Larger images own a page. The default sampler is
nearest. Linear sampling stays inside the source rectangle at texel centers.
A same-size update preserves placement. For images of at most 4 MiB, the
renderer keeps straight pixels from the first upload. It uploads the smallest
changed rectangle or skips an identical update. Larger images upload in full.
Resizing releases standalone storage and detaches incompatible normal maps.
Shared page space stays allocated until renderer release.

Normal maps require a matching, uploaded diffuse. They occupy the same offset
in a parallel RGBA8 page, allocated on demand. An instance selects its map
by the registered normal handle. Unmapped instances use a flat normal. Cookies
and normals remain raw RGBA8 in both spaces.

## Frame encoding

World and screen channels sort independently and stably by depth. World units,
camera rotation and zoom affect the world channel. Screen coordinates are UI
points. Clip rectangles scale to target pixels, round outward and clamp to the
target. Empty clips and missing textures contribute no instances. Adjacent
instances share a draw when their page and scissor agree. Lit world batches
also split when switching between flat and normal-mapped sprites. A mapped
sprite with a flat underlay needs two records, reserved together. Shapes and opaque
white single-texel fills can adopt a neighboring page. Mapped and underlay
sprites still need their own page. The instance stream uses 144-byte records
and stops at the device buffer limit. Draw statistics describe the last preparation.

The scene stores sRGB code values in RGBA8 UNORM by default. The explicit
scene constructor also accepts BGRA8 UNORM. Unsupported scene or surface formats
fail with `InvalidFormat` before allocation. Gamma albedo matches the scene.
Resize preserves its format and keeps the previous canvas on allocation failure. Its view and
texture handles are borrowed until resize or release. Each axis is at least one
pixel. One common downscale respects the device dimension limit and a
16,777,216-pixel area budget. UI layout accounts for this downscale and the
requested UI scale, which has a minimum of 0.25. Non-finite scale changes are ignored.

- Gamma pages store premultiplied code values. With white RGB modulation and
  either no lights or no world items, the world and screen share one pass.
- Linear pages store sRGB-encoded linear premultiplied RGB. The world albedo
  is RGBA16Float. The renderer decodes the sRGB clear color. Light colors and
  modulation are supplied in the chosen lighting space.
- The first lit frame allocates albedo, normal, mask and light accumulation
  targets. The world pass clears and writes all three scene attachments.
  Mask RGB stores source-over coverage for light layers 1, 2 and 4.
  Mask alpha stores normal-map coverage. All sprites attenuate the layers
  and map weight behind them by their opacity, including shapes and underlays.
  Only normal-mapped sprites add new map weight.
  Visible lights add to RGBA16Float. The composite multiplies albedo by the
  sum of modulation and accumulated light, encoding linear results once.
  A nonempty screen channel loads the composite and draws unlit.
- Lights outside the camera bounds, missing cookies and invalid light inputs
  consume no slots. Up to 32 lights are drawn, unshadowed first. Up to eight
  lights with occluding geometry use successive RGBA channels, four per array
  layer. Each used layer clears to white once. A single vertex stream holds
  complete extruded edges, bounded by the device buffer limit and u32 draw
  range. Extrusion reaches at least twice the largest half-extent and at least
  4096 pixels in world units. Excess lights within the light budget still shine
  without shadows.
- The letterbox pass clears black and uses the fractional fit viewport. It
  decodes before an sRGB store and copies code values to UNORM surfaces.

`render_lit` combines `render_scene` with `encode_blit_scene`. A host can instead
write directly to the scene view and use `encode_screen` for the HUD.
Alternatively, `encode_overlay` loads a populated external surface in the
constructor's surface format and blends only screen items at the supplied
window size. It applies the UI scale without canvas downscaling or letterboxing.
`sgl.r2d.encode_scene_png` accepts tightly packed RGBA8 after host readback.
`sgl.r2d.fs.save_scene_png` also reports file write errors. They do not submit work or wait for the GPU.
