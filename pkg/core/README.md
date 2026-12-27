# sgl.core

Add `Dep { name: "sgl.core" }` to your workspace package. All public names
live in `sgl.core`. The game supplies elapsed time, inputs and seeds.

```blood
namespace game

pub fn frame(mut clock: sgl.core.FixedClock, dt: std.time.Duration,
             mut stream: sgl.core.SplitMix64, mut history: sgl.core.Recorder<u16>) {
    clock.begin_frame(dt)
    while clock.step() {
        let input = stream.range_inclusive(0, 5).to_u16()
        history.push_step(input)
    }
    clock.finish()
}
```

Keep the clock, stream and recorder across frames. Start them with
`FixedClock.new()`, `SplitMix64.new(seed)` and `Recorder.new<u16>("v1", 60, seed)?`.
Use `clock.alpha` for drawing. Choose `FixedClock.with_catch_up` for bounded debt.

- [Hashing](hash.blood) uses `CanonicalWrite` for state and `Digest.hash_bytes` for raw bytes.
- [Grid2](grid.blood) borrows rows and individual cells through `row` and `get_view`.
- [Math](math.blood) provides integer vectors and forwards constructors for
  Vec2, Vec3, Vec4, Mat3, Mat4, Quat, Transform, Aabb and Ray. Blood 0.0.25
  has no transparent aliases. Use inferred results or the original `math.*` types.
- [FrameAnimation](anim.blood) takes fps. [AnimationSequence](sequence.blood)
  takes seconds. Add steps to `AnimationSequence.builder()`, call
  `SequenceBuilder.build(move builder)?` and pass a seeded `Rng` to each tick.
- [Predictor](prediction.blood) takes a step closure `{ state,tick,input => ... }`.
  [InputQueue](prediction_queue.blood) orders peer inputs. [SnapshotBuffer](prediction_snapshots.blood)
  supports consuming and read-only sampling.
- [Replay](replay.blood) uses `Recorder.finish(move history).to_bytes()?`,
  `Recording.from_bytes<u16>(bytes)?` and `Replayer.new(move recording, "v1")?`.
  Implement `ReplayInput` for game-specific inputs.

See the [core contract](../../specs/core.md) and run `blood test pkg/core`.
