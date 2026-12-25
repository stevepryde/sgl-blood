# font

A standalone Blood library for TrueType outlines, horizontal metrics and
8-bit antialiased glyph masks. It uses only Blood's standard library and
requires no host capabilities or native code.

Add `Dep { name: "font" }` to a workspace package. Supply the font data as
a byte slice. The returned font owns its decoded outlines and lookup data.

```blood
fn draw_mask(bytes: [u8]) -> (font.Metrics, Vec<u8>) fails { font.Error } {
    let face = font.Font.from_bytes(bytes, font.Settings.default())?
    face.rasterize('A', 32.0)
}
```

## Layout

- Character methods accept Unicode scalars as `u32`, as returned by
  `str.chars()`. Missing characters map to glyph 0. Pass the result of
  `lookup_glyph_index` to the indexed methods when caching glyphs.
- Sizes are pixels per em. Advances, line metrics and kerning scale linearly.
  Add the optional horizontal kerning adjustment to the left glyph's advance.
  A matching GPOS adjustment takes precedence over legacy kerning.
- Outline bounds use a Y-up baseline. The bitmap covers the outward-rounded
  bounds, with the top row first and no padding. On a Y-down canvas place
  its top-left corner at `(pen_x + xmin, baseline_y - ymin - height)`.
  Each byte gives coverage from 0 to 255. The rasterizer integrates
  nonzero winding spans horizontally at 16 sample heights per row.
- An empty outline can have a nonzero advance. Nonpositive and nonfinite
  sizes produce empty metrics and masks and no line metrics or kerning.
  If scaling overflows, the affected query returns empty metrics or no value.

## Formats and limits

Use `font.Settings { collection_index: 1 }` for the second face of a TTC.
The default index is zero. The `scale` setting defaults to 40 for API
compatibility. Curves are flattened at the requested pixel size, so the
setting does not affect precision or advances.

The loader supports sfnt and OpenType fonts with TrueType `glyf` outlines,
short and long `loca`, cmap 12, 4 and 0, horizontal Windows kern 0 and
GPOS PairPos 1 and 2, including extension lookups. It ignores hint programs
and does no script shaping or feature selection. Format 0 supports Unicode
and the ASCII subset of Mac Roman. Compound point attachment supports
explicit outline points only. References to phantom points are unsupported.
CFF outlines are unsupported.

The loader rejects overlapping tables, invalid references and excessive
expansion. It allows 16 levels of components, 65,536 points per glyph and
4,194,304 combined glyph visits and points per face. Each kerning table
is limited to 16 MiB. Masks above 67,108,864 pixels or exceeding the raster
work limit are empty, preserving scaled advances and outline bounds.
Both metrics and rasterization allow up to 1,048,576 sampled edges and
fewer than 134,217,728 combined curve visits and edge intersections.

Run `blood test font` from the workspace root. The tests build fonts in
memory and require no external font files.
