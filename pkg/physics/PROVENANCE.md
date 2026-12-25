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
