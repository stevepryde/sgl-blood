# sgl.r2d

Add `Dep { name: "sgl.r2d" }` to a workspace package. This milestone builds CPU
draw lists, glyph atlases, shadow geometry and immediate-mode UI. GPU passes follow separately.

## Assets and animation

Use `AssetServer.new()` for paths under `assets`, `with_root` for another directory,
or `from_bundle` for in-memory files keyed by relative path. Loading functions
require `std.sys.Fs`. Decoded textures hold straight RGBA8 pixels. Replacing an
asset at the same path preserves its handle. `Assets.get` borrows a slot and
`assets.get_mut(handle) { mut value => ... }` edits it in place.

`AsepriteSheet.load(mut server, "hero.json")?` loads the sibling PNG. Array order
is preserved. Hash keys must number frames from zero without gaps, except for
single-frame exports. `SequenceTags.play_tag` and `play_tags` use inclusive ranges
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
4. Call `list.sort()` to sort each channel by ascending depth, keeping ties in
   submission order and placing NaNs last.

For shadows, pass a far distance at least twice the larger light half-extent.
`shadow_triangles_limited` takes a bounds callback for sharing polygon bounds
between lights. It counts existing vertices against the frame budget and returns
true when the next complete edge cannot fit.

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

Run `BLOOD_NO_VERDICT_CACHE=1 blood test sgl.r2d`. Tests build PNGs and a small
TrueType font in memory.
