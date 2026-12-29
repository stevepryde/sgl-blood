# sgl.r2d

Add `Dep { name: "sgl.r2d", allow_ffi: true }` and
`Dep { name: "sgl.gpu", allow_ffi: true }` to a rendering host. Use the
[native or browser adapter](../gpu/README.md) for `sgl.gpu.Driver`.
The host owns the device, queue, encoder, submission and presentation.
See the [canvas contract](../../specs/r2d.md) for formats, limits and lifetime.

## Assets and animation

The renderer declares `caps: []`. Use `Texture.decode(path, bytes)?`,
`TextRenderer.new(bytes)?` and `AsepriteSheet.parse(json, texture)?` for memory
inputs. For bundled files, keep an `AssetBundle` and a texture table.
Call `bundle.load_texture(mut textures, rel)?` or
`bundle.load_aseprite(mut textures, "hero.json")?`. The latter finds the
sibling PNG in the bundle. Missing entries return `.Missing`.

For disk assets use [`sgl.r2d.fs`](../r2d_fs/README.md). Decoded textures
hold straight RGBA8 pixels. Replacing an asset at the same path preserves its
handle. `Assets.get` borrows a slot and
`assets.get_mut(handle) { mut value => ... }` edits it in place.

Aseprite arrays retain their order. Hash keys must number frames from zero
without gaps, except for single-frame exports.
`SequenceTags.play_tag` and `play_tags` use inclusive ranges
and a fixed duration in seconds. Pass `tag.frame_order()` to the core builder's
`play_frames` for directional playback. Individual frame durations are in milliseconds.

## Drawing a frame

1. Keep one texture table and reuse the draw list. Clear the list at frame start.
2. Add sprites and overlay shapes to `world` or `screen`. World positions use the
   camera's `WorldUnits`. Screen positions use logical pixels. `fit_fractional`
   supplies the viewport for converting window coordinates with `screen_to_world`.
3. Queue text against a persistent `TextRenderer`. Call `end_frame(mut assets, mut list)`
   once per renderer before sorting. Its borrowed slice names the changed texture
   handles. Use the same asset table across frames. The renderer can recycle unused
   atlas pages after each flush.
4. Upload new textures and the changed glyph pages with `renderer.upload_texture(handle, tex)?`.
   Call `renderer.white_texture(mut assets)?` once to upload the white quad used by UI.
5. Record a frame with `render_lit`. It sorts each channel by ascending depth,
   keeps ties in submission order and places NaNs last. Submit before the next frame.

## GPU rendering

Create a renderer once and retain it across frames. The following function records
one frame with an existing renderer.

```blood
namespace game

pub fn frame(mut renderer: sgl.r2d.Renderer, queue: u64, encoder: u64, target: u64,
             width: u32, height: u32, camera: sgl.r2d.Camera, mut list: sgl.r2d.DrawList,
             lights: sgl.r2d.LightFrame) needs { sgl.gpu.Driver } {
    renderer.render_lit(queue,encoder,target,width,height,camera,mut list,lights)
}
```

- `Renderer.try_new(device,queue,w,h,.Bgra8Unorm)?` defaults to gamma lighting.
  Use `try_with_lighting` for explicit lighting space. Both return
  `RenderError.GpuAllocation` if a GPU resource cannot be created. The original
  `new` and `with_lighting` constructors assert on failure.
  For a BGRA overlay use `try_with_scene_format(device,queue,w,h,surface,space,.Bgra8Unorm)?`.
  `scene_format()` reports RGBA8 or BGRA8 UNORM. Surfaces also allow sRGB.
  Unsupported combinations return `RenderError.InvalidFormat` before allocation.
  Match the final view's format. Use `set_filter(.Linear)` for smooth sprite scaling.
- `render_scene` records only the offscreen scene. To add a HUD over a different
  renderer's output, render into `scene_view()`, then call `encode_screen` and
  `encode_blit_scene`. Call `set_target_size` to resize the canvas, or leave it
  fixed and pass the new window dimensions to the blit for letterboxing.
  A failed resize preserves the old canvas. Use `try_set_target_size` to detect it.
- To draw over a populated single-sample surface, call
  `renderer.try_encode_overlay(queue,encoder,target_view,width,height,mut list)?`
  after the 3D pass. It loads the target and blends only the screen channel,
  using the renderer's surface format and UI scale at window resolution.
  Submit before preparing another list on this renderer.
- For a PNG, copy `scene_texture()` to a readback buffer on the host. Strip row
  padding, swap red and blue for BGRA scenes, and call `encode_scene_png(w,h,rgba)?` or `sgl.r2d.fs.save_scene_png(path,w,h,rgba)?`.
- Release the renderer once with `sgl.r2d.Renderer.release(move renderer)` before
  releasing the device.

For shadows, pass a far distance at least twice the larger light half-extent.
`shadow_triangles_limited` takes a bounds callback for sharing polygon bounds
between lights. It counts existing vertices against the frame budget and returns
true when the next complete edge cannot fit.

## Shader development

After editing the [Slang sources](shaders/slang/), rebuild the host or run
[the Blood shader tool](../../docs/getting-started.md#shader-cache-and-authoring) with `metal`, `web` or `spirv` for the selected target.
All four modules use column-major camera matrices. Vulkan and Direct3D 12
compile Slang at pipeline creation. Metal loads precompiled libraries and
WebGPU loads WGSL. Sprite color space is a pipeline constant.

## Immediate-mode UI

Keep one `sgl.r2d.ui.Ui` per interface. Create it with `Ui.new(mut assets)` using
the same texture table as the renderer. Use `set_theme` with `sgl.r2d.ui.Theme.default()`,
`tools_dark()` or `tools_light()`. All positions and sizes are logical screen pixels.

Each frame borrows an `sgl.r2d.ui.Input` and takes ownership of the UI, text renderer
and draw list. The linear `Frame` returns all three from `end()`. This example runs
inside the host loop, with `enabled` and `gain` kept by the application.

```blood
list.clear()
let frame = sgl.r2d.ui.Ui.begin(move ui,move text,move list,input)
frame.panel(sgl.r2d.Rect.new(0.0,0.0,240.0,80.0))
let _ = frame.checkbox("sound",sgl.r2d.Rect.new(8.0,8.0,224.0,24.0),"Sound",16.0,mut enabled)
let slider = sgl.r2d.ui.Slider.new("gain",sgl.r2d.Rect.new(8.0,40.0,224.0,24.0),0.0,1.0)
let _ = frame.slider(slider.label("Gain").step(0.05).disabled(!enabled),mut gain)
let (state,renderer,draw) = frame.end()
ui = move state
text = move renderer
list = move draw
let changed = text.end_frame(mut assets,mut list)
list.sort()
```

Use stable, unique names. Buttons fire on press or focused Enter/Space. Tab and
Shift-Tab follow the previous frame's visible controls within the active popup or
modal. Check `keyboard_captured()` before dispatching shortcuts and
`pointer_captured()` before handling world drags. `has_focus()` identifies text
editing specifically. On window focus loss call `cancel_interactions()` and
`clear_focus()`.

- Feed typed UTF-8 through `Input.chars`, commands through `keys`, and clipboard
  input through `paste`. Retrieve copy or cut output with `take_clipboard_text()`.
  `line_edit` and `line_edit_clear` edit a `str` with a Unicode scalar limit.
- `password_edit_clear` accepts a caller-owned `Vec<u8>` of printable ASCII.
  Reserve the limit up front. Backspace wipes the removed byte and clear wipes
  the backing storage. Only bullets reach the renderer. The host owns input
  strings and should wipe secrets there and in the byte buffer after use.
- `number_field` supports horizontal scrubbing, click-to-edit and step buttons.
  Display precision is capped at 18 decimals for number fields and 8 for sliders.
- Pair `scroll_area_begin` and `scroll_area_end` around content positioned by
  subtracting the offset. Pass the same mutable offset to both calls. The
  innermost hovered scrollable area handles the wheel on exit.
- Pair `overlay_panel_begin` and `overlay_panel_end` each frame. The previous
  visible panel blocks hits below it. `dropdown` owns its popup until selection,
  dismissal or removal. Keep submitting `confirm_modal` with `ModalButtons` until
  it returns `.Some(true)` for confirm or `.Some(false)` for cancel or Escape.

Run `blood test sgl.r2d`. Tests build PNGs and a small TrueType font in memory
and link a [recording GPU host](../gpu_mock/) only for tests.
