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
