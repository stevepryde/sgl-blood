# sgl.anim

Add `Dep { name: "sgl.anim" }` for CPU character animation. The runtime
depends only on `math` and requires no host capabilities or FFI. The caller
supplies the rig, elapsed time, terrain and compiled motion bytes. See the
[animation contract](../../specs/anim.md) for layout and timing rules.

Character types formerly in `sgl.r3d` now live in `sgl.anim` and
`sgl.anim.biped`. The [glTF importer](../r3d_asset/README.md#character-rigs)
returns a ready-to-use rig in `Asset.rig`. Headless tools can construct
`Rig.default()` and populate it directly, as in the
[playback example](../../examples/motion_playback/main.blood).

## Animation and IK

`Rig.node_index(name)` and `Rig.morph_index(node,name)` return a unique
match or `.None`. Use `Pose.rest(rig)` for initial values and reuse the pose,
`IkWorkspace.default()` and `JointMatrices.new()` across frames. For example,
given an imported clip and a compiled spring solver, update in this order.

```blood
pose.sample(rig,clip,time,.Loop)
let _ = pose.solve_look_at(rig,aim,target,1.0,mut workspace)
springs.step(rig,mut pose,world,wind,dt)
pose.joint_matrices(rig,mut palette)?
```

- `sample` resets to rest before applying step, linear or cubic spline
  channels. `.Clamp` holds endpoints and `.Loop` wraps at `clip.duration()`.
  Use `set_rest` on frames without a clip.
- `blend` and `blend_masked` crossfade local transforms and morph weights.
  `BoneMask.all`, `none` and `subtree` create masks. Setters and `invert`
  mutate in place. Morph weight is independent of the node subtree.
- `add` and `add_masked` take a source and reference pose and allow signed
  weights. To reuse deltas, call `source.convert_to_additive(reference)`
  once, then `pose.add_additive(source,weight)` or
  `pose.add_additive_masked(source,mask,weight)`. Blood 0.0.27 flags
  `make_additive` as a constructor name, so the in-place conversion uses
  `convert_to_additive`.
- `node_global` queries asset space. `solve_two_bone_ik` takes a
  `TwoBoneIk`, asset-space target and pole, weight and mutable workspace.
  It preserves intervening nodes and rejects singular or nonuniform scale.
  `solve_look_at` takes parent-first `LookAtBone` entries with local axes
  and yaw and pitch limits in radians. Both return whether they solved.
- Read `palette.matrices()` in joint order. Call `pose.local_matrices(mut locals)`
  and `rig.joint_matrices(locals,mut palette)` for a separate local matrix
  buffer. A count mismatch or missing node clears the output and fails
  with `RigError`.

## Spring bones and cloth

Use `SpringBones.from_rig(rig,sheets)?` for authored springs or
`SpringBones.new(rig,chains,sheets,colliders)?` for manual chains.
`Chain.from_root` follows single children to a fork or leaf. A positive
`tip` adds a terminal segment. A `Sheet` links adjacent chains by index,
optionally closing the loop or adding shear diagonals. Lengths and radii
are local, forces are in world space and `max_angle` is in radians.

Supply a fresh animated pose each frame. The solver runs at 60 Hz, caps
each call at eight ticks and interpolates the pose between ticks. Use
`reset()` after a teleport. Invalid simulation inputs reset motion without
writing partial rotations. Blood callbacks are inline at the call site.

```blood
springs.step_with(rig,mut pose,world,{ chain,root => wind_at(chain,root) },dt)
springs.step_with_bones(rig,mut pose,world,dt,{ sample => wind_at(sample.chain,sample.tail_world) })
```

Use one stepping method per frame. The first callback runs once per active
chain per tick in authored order. The second receives a `SpringBoneSample`
per simulated bone with its index, chain fraction, world tail and velocity.
The solver adapts [Godot Engine code](LICENSE-godot.txt).

## Motion matching and actions

The [offline compiler](../../scripts/motion_compiler/README.md) converts
local GLB or BVH clips into a locomotion database and actions. The
[playback example](../../examples/motion_playback/main.blood) loads them
without a GPU. Use `MotionDatabase.from_bytes(bytes,joints.len())?` for
SGMM locomotion and `MotionTake.from_bytes(bytes,joints.len())?` for each
SGMT action. Pass a loaded action to `actor.play(take)?`. Bind both files
to the joint order used at compile time.

Use a fixed 60 Hz clock. A `MotionRoot` gives world position in metres and
yaw in radians about +Y, with zero facing +Z. Bind distinct rig nodes in
database order, hips first. Supply left then right `MotionFoot` bindings.
Each specifies a leg chain, signed knee axis, shoe-to-ankle rotation, three
sole points (heel, ball, toe), half width and clearance. Keep ancestors of
the hips at rest and the leg chains at positive uniform scale.

Build a `MotionTake` from at least two `MotionFrame` samples and frame-major
unit quaternions. Hip translation and rotation use the moving heading
frame. Other rotations are parent-local. Each grounded frame supplies
two support scores in 0..1. Use `.None` for flight to release both feet.

```blood
let bytes = sgl.anim.MotionDatabase.bake(rig,joints,feet,takes)?
let db = sgl.anim.MotionDatabase.from_bytes(bytes,joints.len())?
let actor = sgl.anim.CharacterAnimator.new(db,rig,joints,feet)?
let hooks = sgl.anim.FlatFloor {}
let root = sgl.anim.MotionRoot {}
let intent = sgl.anim.MotionIntent.new(root.yaw)

// Once per simulation tick
let path = intent.update(root,direction,speed,.None)
let step = actor.tick(rig,root,path,mut hooks)?
root = step.root
actor.pose().joint_matrices(rig,mut palette)?
```

Bake outside the frame loop. Takes need continuous yaw, root Y of zero,
support on every frame and no warp window. At least one take must have
37 frames. `to_bytes()` returns the original padding-free little-endian
SGMM v1 image. Matching searches every eight ticks using a two-level
AABB index, predicted targets 12, 24 and 36 ticks ahead and feedback
from the last solved pose. Blending retains the two poses before IK.

- For direct steering use `MotionTrajectory.from_velocity` or supply
  `next` and three world-space `future` targets. Pass the resolved root
  back on the next tick. Use `reset()` on teleport.
- `set_adaptation` controls terrain reach, stride, orientation and slope.
  `CharacterHooks` uses mutable generic dispatch. Implement all seven
  methods for a custom world. Generated gait queries `path_height`,
  actions query `warp_target`, then `resolve` returns the actual root.
  Apply pose changes in `layers`, supply `floor_height` per probe and
  world-space `HandTarget` values in `hands`, then finish in `secondary`.
  Keep the rig and pose layout fixed. `FlatFloor` supplies a level floor
  at Y=0 and leaves motion unchanged.
- `play`, `play_from` and `cancel_action` preserve outgoing velocity.
  `with_warp_window` selects an action interval by original frame index.
  `set_locomotion` switches databases with the same joint order.
  Bind optional SGTN v2 weights with `MotionTransitionModel.from_bytes`
  and `actor.with_transition_model(model)?` before the first tick.
- Blood owns copies of database, take and model data at binding or
  playback selection. Selecting byte-identical SGMM data keeps the
  cursor. Ordinary warmed ticks reuse actor storage. Planning a new
  action or footwork sequence allocates its samples.

## Generated bipeds

`sgl.anim.biped.Model.from_bytes` reads SGBP v2. Its length-delimited
sections contain a JSON profile, gait and transition weights, then
optional refinement, gesture, footwork and action networks. The profile
must match all 22 named joints, their hierarchy and global rest frames.

```blood
let model = sgl.anim.biped.Model.from_bytes(bytes)?
let controller = sgl.anim.biped.Controller.new(model,rig,root)?
let terrain = sgl.anim.FlatFloor {}
controller.move_towards(direction,speed)
let step = controller.tick(rig,terrain)?
controller.pose().joint_matrices(rig,mut palette)?
```

Use `face` for strafing, `set_crouch` for posture, `steps`, `pivot` and
`jump` for footwork, and `perform` or `perform_at` for named actions.
`set_layers` selects natural motion, `set_idle` binds an idle clip,
`set_gesture` supplies a reach and `equip` enables one- or two-hand carry.
Implement `Terrain` for custom height, path height, guidance and walkability.

For direct control, `model.bind(rig)?` returns an animator and a `Body`.
Use `body.joints()`, `body.feet()` and `body.anchors` for the mapped
geometry. Optional `refiner`, `gestures`, `footwork` and `actions(rig)?`
provide separate actor state. `Footwork.plan_series` takes a `Request<T>`
and an inline step selector. `Crouch.update` and `Handoff.finish` take
`CrouchInput` and `Demand` respectively to name their boolean options.

See the [sgl-tech](LICENSE-sgl-tech.txt) and
[Motion-Matching](LICENSE-motion-matching.txt) licenses.

## Checks

```sh
BLOOD_NO_VERDICT_CACHE=1 blood test sgl.anim
```
