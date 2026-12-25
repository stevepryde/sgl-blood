# ktx2

A pure Blood [KTX 2](https://github.khronos.org/KTX-Specification/ktxspec.v2.html)
container reader. It needs only the standard library, with no FFI or capabilities.

```blood
let reader = ktx2.Reader.new(bytes)?
let header = reader.header()
let base = reader.level_data(0, max_uncompressed_bytes)?
```

The reader validates the header, section ranges, descriptor blocks, metadata
and mip index before retaining an owned copy of the file. Level zero is
the largest mip. `header().level_count` preserves a request to generate
mips (zero), while `level_count()` counts stored levels (at least one).
`level_index(i)` and `level_raw(i)` return `.None` for a missing level.
Raw bytes borrow the reader.

`level_data(i, limit)` returns an owned copy for plain levels or calls
`std.compress.zstd` for Zstandard. It rejects a declared size over the
per-level limit before decoding, caps output at that declaration and
requires an exact length match. BasisLZ, Zlib and unknown schemes allow raw
access and return `UnsupportedSupercompression` on decode. GPU block data
stays block-compressed. Applications should check expected sizes for their
image format and budget the whole chain before loading multiple levels.

`dfd_basic()` exposes the Khronos version 2 basic descriptor when present.
Block dimensions are actual sizes. A stored dimension of 255 cannot fit
after conversion and is rejected. `key_values()` returns UTF-8 keys and
binary values, preserving embedded and trailing zeroes in the values.
`Format.from_vk` and `vk_code()` preserve unrecognized Vulkan format codes.
