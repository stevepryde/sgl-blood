# Physics provenance

This package adapts SGL's Rust `crates/sgl-physics` and its algorithm
notes to Blood. The following MIT-licensed sources are by Erin Catto.
Box3D also credits Dirk Gregorius for portions of `src/distance.c`.

| Project | Revision | Notice |
| --- | --- | --- |
| [Box2D v3.2.0](https://github.com/erincatto/box2d/tree/178495ba35695aefe9c321e569d2277f06db3b90) | `178495ba35695aefe9c321e569d2277f06db3b90` | [MIT](LICENSE-box2d.txt) |
| [Box3D v0.1.0](https://github.com/erincatto/box3d/tree/8441b4a06d6d09dcfb0b0f704df4d847d1437b92) | `8441b4a06d6d09dcfb0b0f704df4d847d1437b92` | [MIT](LICENSE-box3d.txt) |

## Algorithms adapted through SGL

| Blood files | Source functions |
| --- | --- |
| `convex`, `simplex`, `kernel`, `shape` | Box2D and Box3D distance queries, support points, barycentric simplex solvers, witness points, shape casts and rotation math |
| `ray`, `span` | Box3D sphere, capsule and two-sided triangle casts, Box2D polygon clipping |
| `push` | Box2D `b2SolvePlanes` for soft contact |
| `planar`, `planar_sweep` | Box2D `b2IntegrateRotation`, `b2GetSweepTransform`, `b2MakeSeparationFunction`, `b2FindMinSeparation`, `b2EvaluateSeparation`, `b2ComputeTimeOfImpact` |
| `planar_manifold`, `planar_polygons` | Box2D contact registry, circle and capsule pairs, `b2CollidePolygonAndCircle`, `b2CollidePolygons`, scalar `b2FindMaxSeparation`, `b2ClipPolygons`, `b2ComputeSegmentDistance` |
| `planar_bump` | Box2D contact solver normal, friction and restitution rows for one point |
| `triangle_set`, `surface` | Box3D mesh build, median and half splits, depth-first stack traversal, `b3TestBoundsOverlap` and `b3TestBoundsRayOverlap` |
| `height_field` | Box3D cell coordinates and diagonal from `b3GetHeightFieldCellCorners` and `b3QueryHeightField` |

## SGL adaptations

- Scalar arithmetic, power-of-two simplex scaling, relative coordinates,
  bounded searches and pair-specific tolerances keep queries deterministic.
  The two dimensions share a shape cast. Ray spans retain both crossings.
- Two capsules use two-sided polygons. Swapped manifolds restore the
  caller's normal direction. The bump repeats the normal row without
  restitution after friction. There is no warm start or joint solver.
- **Departure 17 from SGL's provenance** covers rotating pairs that meet
  and separate between endpoints. The search bounds angular travel by
  the reach times the maximum rate of the normalized heading blend.
  If a fixed separating axis cannot certify a time interval, the search
  checks its midpoint and subdivides. Exhaustion yields a conservative
  failure fraction. A manifold refines the point at contact.
- SGL sorts corners and faces, filters degenerate triangles, matches
  shared edges by position and distinguishes seams, valleys and ridges.
  Each mesh triangle has its own padded bounds. Median subdivision
  switches to halving to bound depth. Height samples retain full precision
  and use the shared cell walk. Both worlds offer ordinary convex colliders.

The seeded surface drive and planar pile-up in the tests use SGL's
`tests/sgl-physics/tests/parity.rs` scenes and frozen digests.

## Independent collision checks

The test cases follow SGL revision `db552817`, under `tests/sgl-physics/tests/`.
`property_tests.blood` adapts the box sweeps and projectile steps from
`properties.rs`. The fixed seeds drive Blood's SplitMix64. The checks use
box edges in world coordinates and sample missed paths at 65 points.

To reproduce the fixed references in `oracle_tests.blood` and the turned
boxes in `planar_tests.blood`, use the inputs in each test with Parry
0.31.1 (`parry2d` and `parry3d`, Apache-2.0). Only the results are stored.

- As in `oracle_parry.rs`, replace capsules with centre segments for
  `query::distance` and subtract the capsule radii. Use the full shapes
  for `cast_ray_and_get_normal` and `query::cast_shapes`, with the target
  stationary and first, the given displacement and a time limit of 1.
  The two cast limits use `target_distance` of 1.25 times the contact
  tolerance (0.009375 for the capsules, 0.003125 for the ball) and zero.
  A ray has no contact tolerance.
- As in `oracle_parry_surfaces.rs`, make a `TriMesh` from the triangles of
  a Parry `HeightField` with the given row-major samples, scale (3, 1, 1.5)
  and centre (0.5, 0.5, -0.25). Query the mesh from both sides.
- For the planar pair, use `query::contact` with zero prediction. For
  impact, bisect `query::distance` for the 1.25 and 0.75 tolerance gaps
  using the heading interpolation in `oracle_parry_planar.rs` (`angle_at`).
