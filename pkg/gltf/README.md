# gltf

A standalone glTF 2.0 and GLB v2 reader in pure Blood. The package has no
dependencies outside the standard library, uses no FFI and requires no
capabilities. The caller owns file access, URI resolution and image decoding.

## Parse and read

`gltf.parse(bytes)?` detects GLB by magic and returns a document and optional
BIN payload. Use `parse_json` for a JSON document or `parse_glb` to split a
container into raw `json` and optional `bin` bytes, including chunk padding.
The GLB header length must match the input exactly. Unknown later chunk types
are skipped.

Supply buffers in document order. For GLB, put the embedded BIN payload at
index zero when the first buffer omits its URI. For a URI, call
`decode_data_uri(uri, max_bytes)?`. It returns `.None` for external references
and accepts strict standard base64 with or without padding. The limit applies
to decoded bytes per call and is checked before allocation.

For external and data URIs, the caller must check that the resolved bytes
cover the declared `byteLength`. Readers check only the views they use.
This allows a shortened meshopt buffer when all referenced views are
available after decompression. A URI-less first GLB buffer requires a BIN
chunk covering its declared length, with up to three padding bytes, unless
`EXT_meshopt_compression.fallback` is true.

```blood
fn positions(doc: gltf.Document, primitive: gltf.Primitive, buffers: [Vec<u8>])
    -> Vec<[f32; 3]> fails { gltf.Error } {
    let .Some(id) = primitive.attribute("POSITION") else { fail .InvalidAccessor }
    gltf.read_vec3_f32(doc, id, buffers)?
}
```

| Reader | Result per element |
| --- | --- |
| `read_indices` | Unsigned scalar widened to `u32` |
| `read_scalars_f32` | Scalar converted to `f32` |
| `read_vec2_f32`, `read_vec3_f32`, `read_vec4_f32` | Exact vector width, including RGB as VEC3 |
| `read_mat4_f32` | 16 floats in glTF column order |
| `read_joints_u16` | Four unsigned byte or short joint IDs widened to `u16` |
| `read_weights_f32` | Four floats or normalized unsigned byte or short weights |

Parsing checks core references, node trees, accessor layouts and declared
ranges. Reads check actual storage, apply byte strides and integer
normalization, and overlay strictly increasing sparse entries. A missing
base view supplies zeros. Each accessor is limited to 4,194,304 elements.
Matrix reads are limited to 1,048,576 elements so each result fits within
64 MiB. The caller controls the total budget across reads.

## Extensions

The model exposes punctual lights, texture transforms, unlit materials and
emissive strength directly. Raw `extensions` and `extras` values retain
application data such as morph target names, meshopt descriptors, GPU
instancing attributes, additional material properties and VRM springs.
The caller decides which required extensions it supports, validates their
payloads and supplies decompressed buffers before reading compressed views.

Run `blood check`, `blood lint gltf` and `BLOOD_NO_VERDICT_CACHE=1 blood test gltf`
from the workspace root.
