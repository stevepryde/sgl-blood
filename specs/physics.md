# Physics contract

`sgl.physics` uses `sgl.core` and Blood math. The caller supplies all
state and time. There is no clock, I/O, threading, FFI or unsafe code.
Use scalar IEEE-754 `f32` operations in axis order without fused multiply-add
or platform trigonometry. Widen intermediate values to `f64` for round-shape
squared distances and height-field clipping where needed to preserve range
or precision. Keep geometric calculations relative to the query origin.
Use stable numeric tie breaks independent of visitor order.

## Shapes, worlds and motion

- A box uses nonnegative half-extents, a ball a radius, and a capsule
  the segment from minus to plus its half-axis swept by its radius.
  A 2D polygon has 3–8 strictly convex counterclockwise vertices. A 3D
  hull has 1–16 support points. A cut keeps the part of a box at or below
  the plane. A 3D cut is parallel to at least one axis.
- A collider has a game id, shape, position, layers, kind, optional cut,
  velocity and push response. One-way colliders require uncut boxes.
  Sensors report occupancy without blocking. Masks match on any common bit.
- A world's axis count must match the query. The visitor uses three lanes
  with zero z for 2D. A pair visits both worlds and propagates failure.
  Cells include both boundaries. A walk exceeding 4096 cells or steps
  fails with `Unanswered`. A failed move leaves mover state unchanged.
- Ray and cast hits use fractions of a displacement. Earliest hits win,
  then lower id, position, normal, shape and cut. Rays meet two-sided
  triangles exactly to rounding. Shape sweeps use a contact tolerance.
  Overlaps and sensor ids are sorted and deduplicated. Closed ray spans
  include sensors. Omit the entry normal at fraction zero and the exit
  normal at fraction one, including endpoints on the boundary. Spans
  support 3D convex hulls, two-sided triangle crossings and coplanar rays.
  A one-vertex hull (point) or two-vertex hull (segment) yields no span.
- `cast_with` and `ray_with` take a final `QueryFilter`. Both flags default
  to false, preserving `cast` and `ray`. `include_sensors` admits occupied
  sensors under the same layer mask. `report_initial_overlap` reports strict
  overlap at fraction zero, even for zero displacement. A ray starting
  inside has zero normal. A boundary entry keeps the outward normal.
  Both queries use the same hit ordering and allocate no heap storage.
- A mover classifies floors and ceilings against normalized up and a
  threshold strictly between zero and one. Skin, snap distance and
  blocking epsilon are finite and nonnegative. Slides resolve up to three
  contacts in 2D or four in 3D. The fixed-step mover also supports moving
  platforms, push-out, steps, ledge guarding and one-way drop-through.

## 3D surfaces

`TriangleSet` and `HeightField` report three axes. Both offer solid,
two-sided, all-layer convex triangles at their bounding-box centers.
One id may cover the surface, otherwise supply one per triangle or cell.

- A mesh takes triples of valid indices into finite positions, up to
  2^20 input triangles. Sort each triple by coordinates and the faces by
  id then corners. Count and omit faces with overflowing geometry or
  cross-product length at most four machine epsilons times the product of
  edge lengths after scaling. The tree has at most four faces per leaf,
  switches from median to half splits at depth 44 and uses a 64-slot stack.
  Test each face's bounds against the region or sweep. More than 4096
  matching faces fails with `Unanswered` through `World`.
- Exactly two faces sharing an edge can continue a surface. Bends within
  five degrees continue on either side. A valley continues on its inner
  side. Ridges and open or multiply shared borders retain the kernel
  contact. A vertex continues only when both adjoining edges do. Movers
  block motion into the continuing face and pass tangentially across it.
- Heights are finite row-major offsets on an xz grid with +y up, at least
  2 by 2 and at most 2^22 samples. Require positive finite spacing, finite
  origin and heights after translation, strictly advancing grid coordinates
  and finite combined span. Split each cell from its front-right to its
  back-left corner, joining `(c+1,r)` to `(c,r+1)`. Clip the cell walk to
  the grid. Height-field contacts retain their kernel normals.
- Each surface's `World` walk rejects excess work before calling the
  visitor. Meshes count matching faces and fields limit cells and steps.
  Direct `visit_near` and `visit_along` calls stream matching faces once,
  without a counting pass, query cap or heap allocation. Zero displacement
  visits the same faces as `visit_near`. Fields clip the sweep to the xz
  grid before computing padding or cell indices, then clip each reached
  row to the swept footprint. Direct visits fail with `Unanswered` only
  for nonfinite inputs or unrepresentable coordinates after clipping.
- Construction errors are `Indices`, `TooMany`, `NotFinite`, `Ids` or
  `Grid`. A downward `ground_under` ray starts at `point.y + max_height`
  and ends at `point.y - depth`. Return the first height, normal and id,
  or no ground for a miss, nonfinite inputs, negative ranges or zero length.

## Planar vehicles

`sgl.physics.planar` operates on game-owned 2D bodies. The position is
the center of mass. Normalize the heading pair before use. For a turn
`d = spin * dt`, normalize `(c - d*s, s + d*c)`. During a sweep normalize
the linear blend of the two headings. Positive spin is counterclockwise.
Zero inverse mass or inertia disables the corresponding impulse response.
Ignore bodies with invalid geometry, a zero heading, nonfinite data,
negative inverse mass or inertia, or an unrepresentable step.

- `time_of_impact(a,b,dt)` uses both velocities and spins. Report
  `Separated`, `Overlapping`, `Hit` or `Failed`. A failure guarantees
  clearance only up to its fraction. The search allows 20 outer iterations,
  8 push-backs and 50 root iterations. Check intermediate contact with
  at most 32 distance queries per search and up to three searches.
- The contact tolerance is 1% of the smaller positive extent, capped by
  a quarter of each positive radius and raised to cover coordinate rounding.
  A manifold has up to two points, a normal from a to b and the deepest
  penetration. Negative depth denotes a gap within four tolerances.
  Coincident round features can have zero normal.
- `bump` updates both bodies and returns their velocities, spins and
  impulses. Apply restitution along the normal, friction bounded by the
  first normal impulse times friction, then a push-only normal correction.
  Restitution and friction must be finite and nonnegative.
- `advance` processes eligible pairs in body order, lowest id first.
  A pure id filter controls both impact and separation. Resolve earliest
  approaching contacts first and break time ties by pair order. Reuse
  answers while both motions are bit-identical. After at most 64 impacts
  move through the remaining time, then separate overlaps by inverse mass
  for at most 16 passes. Settings may lower either limit. Nonpositive or
  nonfinite step lengths leave bodies unchanged.

## Canonical writes

Use `StateHasher` with float bits as u32 and vector components in axis order.
Ids are u64. Write only active contact samples.

| Type | Fields in order |
| --- | --- |
| Ground | height, normal, id |
| Body | id, shape, position, heading, velocity, spin, inverse mass, inverse inertia |
| Manifold | normal, depth, u8 count, each point and its signed separation |
| Bump | velocity and spin of a, velocity and spin of b, normal and friction impulses |
| Impact | a, b, time fraction, point, normal, impulse |
| Toi | u8 tag (0 separated, 1 hit, 2 overlapping, 3 failed), fraction for hit or failure, contact for hit, presence bool and optional contact for failure |
| Planar contact | point, normal |
