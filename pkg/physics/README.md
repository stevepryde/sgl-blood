# sgl.physics

Use `math.Vec2` or `math.Vec3` consistently within each world. The game
owns its colliders, mover state and simulation step. Pass displacements
to queries and velocities to the fixed-step APIs.

## Choose a world

- A slice or vector of colliders works for small scenes. Use
  `ColliderSet.new` for an indexed scene with insert, remove, position
  and velocity updates. Use `CellWorld.new` with a `CellColliders`
  provider for tiles or voxels in cell-local units.
- In 3D, build a `TriangleSet` from indexed positions for a level or
  a `HeightField` from row-major samples for terrain. Both take one id
  for the whole surface or one per triangle or cell. Handle
  `SurfaceError` at construction. Check `mesh.degenerate()` for dropped faces.
  Each surface rejects oversized `World` walks before visiting any face
  (4096 mesh faces or 4096 terrain cells or steps). For larger walks use
  `visit_near(lo, hi, visit)` or `visit_along(lo, hi, delta, visit)` directly
  on the surface. Both stream once without allocating. Invalid coordinates
  can still return `Unanswered`.
- Use `WorldPair { first, second }` for two worlds of the same dimension.
  Propagate `Unanswered` if a query exceeds a walk limit. A successful
  `.None` means the query found no hit.

## Query or move

Build a `Shape` with `.Box` half-extents, `.Ball` radius, `.Capsule`
half-axis and radius, or `.Convex` from `Convex.polygon` (2D) or
`Convex.hull` (3D). Start with `Collider.new(id, shape, position)`.
Use its builders to set layers, kind, velocity, push response or a box cut.

| Goal | API |
| --- | --- |
| Measure a gap or collect intersections | `distance`, `overlaps` |
| Find a first hit or closed ray intervals | `ray`, `cast`, `ray_spans` |
| Track trigger ids and transitions | `sensors_at`, `sensor_events` |
| Stop at a skin distance or slide along faces | `move_and_collide`, `slide` |
| Probe a floor or ledge | `snap_to_ground`, `find_ledge` |
| Advance a character | `move_and_slide(mut state, body, dt, world, config, options)` |
| Sample a wheel's ground in 3D | `ground_under(point, max_height, depth, world, mask)` |

Pass a final `QueryFilter` to `cast_with` or `ray_with` for allocation-free
picking. Set `include_sensors` to include triggers and `report_initial_overlap`
to return a hit at zero when starting inside. Both default to false.
An inside ray has zero normal. A boundary entry keeps its outward normal.
Use `ray_spans` for closed entry and exit intervals, including 3D hulls
and triangles. A 3D hull with one point or two endpoints represents a
point or segment and produces no ray span. A span has no entry normal at
fraction zero and no exit normal at fraction one.

Create `MoverConfig` from `MoverSettings` with the game's up direction,
skin, snap distance, floor threshold and blocking epsilon. `MoverOptions`
selects step height, ledge guarding, drop-through and layers. Read
`Contacts` for the applied motion and supporting collider.

## Vehicles

Use `sgl.physics.planar.Body` for cars, discs and props in a plane. Set
heading to a nonzero cosine/sine pair. Use `box_inverse_inertia` or
`disc_inverse_inertia` for uniform bodies. Zero inverse mass and inertia
make an obstacle immune to impulses.

`time_of_impact(a, b, dt)` sweeps both bodies. `manifold(a, b)` gives
contact points and penetration. `bump(mut a, mut b, point, normal,
restitution, friction)` updates velocities and spins for a single contact.
For a whole step, call `advance(mut bodies, dt, settings, collide)` with
`Settings.new(restitution, friction)`. Its id filter can exclude cars on
different decks. It returns impacts in time order.

See the [contract](../../specs/physics.md) and [source credits](PROVENANCE.md).
Run `blood test sgl.physics` from the workspace root.
