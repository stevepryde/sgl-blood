# mikktspace

Pure Blood MikkTSpace tangent frames for indexed triangle lists. The package
uses only the standard library and requires no capabilities or native code.

```blood
let frames = mikktspace.generate_default(positions, normals, uvs, indices)
if !frames.is_empty() && frames[0] is .Some(frame) {
    let xyzw = frame.encoded()
}
```

Supply position and normal slices of `[f32; 3]`, UVs of `[f32; 2]` and
`u32` indices. Triangulate quads before calling. Each output corresponds
to one input **index**, in order. Split a shared vertex if its corners get
different frames. The fourth component is the sign in
`bitangent = sign * cross(normal, tangent)`. Pass UVs with V increasing
upwards. For glTF, pass `[u, 1.0 - v]` as SGL does.

`generate_default` uses 180°. `generate_triangles` takes a final angle in
degrees from 0 through 180. Welding compares the bits of positions, normals
and UVs, including signed zero. Matching edges connect corners of the same
UV orientation. Both projected axes must meet the angular threshold.
Projected corner angles weight the sum. For complex fans, comparisons can
take quadratic time in the number of triangles meeting at a welded vertex.

Invalid thresholds return all `.None`. Missing attributes, incomplete
triangles, zero position or UV area and unusable directions leave affected
corners empty. Unreferenced vertices contribute no corners.

## Provenance

This is an altered Blood adaptation of Morten S. Mikkelsen’s
[MikkTSpace](https://github.com/mmikk/MikkTSpace) via
[bevy_mikktspace 1.0.0](https://docs.rs/crate/bevy_mikktspace/1.0.0)
with corrected vertex welding and edge sorting. It uses an iterative fan
walk, computes the sign from the projected frame and leaves degenerate
triangles empty instead of borrowing neighboring frames. The tests include
reference outputs from Bevy at two thresholds. The Zlib and MIT notices
are in [THIRD_PARTY_NOTICES.txt](../../THIRD_PARTY_NOTICES.txt).
