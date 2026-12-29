# Character animation contract

[`sgl.anim`](../pkg/anim/README.md) owns skeletal animation, inverse
kinematics, spring bones, motion matching and generated bipeds. The caller
owns asset loading, clocks and rendering. The runtime requires no host
capabilities or FFI.

## Rigs and poses

- Node indices refer to the rig's node array. Parents may follow children.
  Keep the hierarchy acyclic. Names resolve only when unique, with morph
  names scoped to one node.
- A pose stores local transforms in node order and weights in morph order.
  Sampling resets to rest, then applies step, linear or cubic spline channels.
  Clamp holds the endpoints. Loop wraps at the latest channel end time.
  Apply layers and IK before spring simulation.
- Two-bone targets, poles and look-at targets use asset space. Look-at
  chains run parent first. Angles are in radians.
- Compose each joint's global transform with its inverse bind matrix in
  joint order. A local count mismatch or missing node clears the palette
  and returns `RigError`. Reuse the pose, IK workspace and palette each frame.

## Spring simulation

Supply a fresh animated pose and world transform each update. Chains own
the paths between authored joints, including skipped nodes. Reject shared
nodes and invalid descendant paths. Use local lengths and radii and world
forces. Step at 60 Hz with at most eight ticks per update. Reset after
teleports. Invalid simulation inputs reset motion without applying partial
rotations.

## Motion matching and bipeds

Advance the actor or biped controller once per 60 Hz tick. Use metres,
+Y up, yaw in radians and +Z forward at zero yaw. Feed the resolved root
into the next tick. Keep the joint order fixed across locomotion, actions
and rig bindings, with hips first and feet in left, right order.
The SGMM v1 matcher uses targets 12, 24 and 36 ticks ahead. SGBP v2
profiles must match the 22 named joints, hierarchy and global rest frames.
Reuse actor state across ticks. Binding models and planning actions or
footwork may allocate.

## Offline motion actions

The [compiler](../scripts/motion_compiler/README.md) and
`MotionTake.from_bytes(bytes,joints)` exchange SGMT v1 at 60 Hz. The
little-endian header contains the four bytes `SGMT`, version and joint
count as u16, then frame count and a warp flag as u32. The flag is 0 or 1.
When present, two u32 frame indices satisfy `start < end < frame_count`.
Use the same joint order as the SGMM database.

Each frame stores seven f32 values (root XYZ in metres, yaw in radians,
hip XYZ), a u8 contact flag, two f32 support scores if the flag is 1,
then one XYZW quaternion per joint. A flag of 0 releases both feet.
The stream has no padding or trailing bytes. Reject invalid flags, a
zero or mismatched joint count, fewer than two frames, incomplete data,
nonfinite transforms, non-unit rotations and scores outside [0, 1].
Recipe flight ranges use integer ticks with an exclusive end at or before
the frame count. A warp's end names a frame in the take.
