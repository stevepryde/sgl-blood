# bcdec

A standalone Blood package for decoding BC1–BC7 textures. It uses only the
standard library and requires no FFI or capabilities.

```blood
let pixels: [u8; 64] = [0; 64]
bcdec.bc7(block, mut pixels, 16)?
let image = bcdec.decode_bc7_rgba8(blocks, width, height)?
```

## Single blocks

Each call reads one compressed block and writes four rows of four pixels.
Pass the distance between row starts as the pitch. The decoder leaves row
padding untouched. BC4, BC5 and BC6H take a final `is_signed` argument.

| Function | Input bytes | Output | Minimum pitch |
| --- | ---: | --- | ---: |
| `bc1` | 8 | RGBA8, including one-bit transparency | 16 bytes |
| `bc2` | 16 | RGBA8, explicit alpha | 16 bytes |
| `bc3` | 16 | RGBA8, interpolated alpha | 16 bytes |
| `bc4` | 8 | R8 UNORM or SNORM | 4 bytes |
| `bc5` | 16 | RG8 UNORM or SNORM | 8 bytes |
| `bc6h_float` | 16 | RGB32F, unsigned or signed HDR | 12 floats |
| `bc7` | 16 | RGBA8 | 16 bytes |

The `BC1_BLOCK_SIZE` through `BC7_BLOCK_SIZE` constants give the input
sizes in bytes, including `BC6H_BLOCK_SIZE`. SNORM values use two's-complement
bytes. Reserved BC6H modes yield black. Invalid BC7 modes yield transparent black.

## Images

`decode_bc1_rgba8`, `decode_bc3_rgba8` and `decode_bc7_rgba8` take
`(blocks, width, height)` and return a tightly packed `Vec<u8>`.
`decode_bc6h_rgb32f` also takes `is_signed` and returns a `Vec<f32>`.
Supply complete blocks in row-major order. The decoder crops the right and
bottom edges to the requested dimensions and ignores trailing bytes.

- `Error.TruncatedBlock` means the input lacks a complete block.
- `Error.BufferTooSmall` means the pitch is shorter than a row or the
  destination cannot hold three pitches and the last row.
- `Error.InvalidDimensions` means a dimension is zero or the decoded image
  exceeds the portable allocation limit of 2,147,483,647 bytes.

Ported from [bcdec at 3b29f8f](https://github.com/iOrange/bcdec/tree/3b29f8f44466c7d59852670f82f53905cf627d48)
under the [MIT license](LICENSE-bcdec.txt), matching `bcdec_rs` 0.2.1 for
precise signed and unsigned BC4/BC5 decoding. The block tests use frozen
`bcdec_rs` 0.2.1 output, including exact binary32 bit patterns for BC6H.
