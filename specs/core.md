# Core

## 1. Boundary

`sgl.core` has no I/O, clocks, threads, FFI, unsafe code or other SGL
dependencies. The caller owns the loop, time, entropy and simulation rules.
Equal inputs must produce equal results on native and wasm32. Floating-point
math uses Anomaly's `math` types. Integer coordinates use `IVec2`, `IVec3`
and `UVec2` with checked arithmetic.

## 2. Fixed steps

`FixedClock` defaults to 60 Hz. A positive finite frequency must yield a
representable step of at least one nanosecond after rounding `1.0 / hz` to
the nearest nanosecond (half away from zero, matching Rust `Duration`). Call `begin_frame` with a `std.time.Duration`, drain `step()`
and call `finish()`. Negative elapsed time counts as zero. The accumulator
uses saturating unsigned nanoseconds. Report discarded time in `dropped_dt`,
saturating at the largest signed duration.

Render pacing accepts at most one step of elapsed time per frame. With
`CatchUp`, execute at most `max_steps_per_frame` (positive), retain at most
`max_debt_steps` whole steps and discard excess whole steps. Both policies
preserve fractional time. `alpha` is the remaining fraction in [0, 1),
excluding debt. `steps_this_frame` counts successful steps.

## 3. Canonical hashing

`StateHasher` streams untagged little-endian fixed-width integers and one
byte for booleans (0 or 1) into BLAKE3. Bytes and sequences begin with a
checked u32 count. A `CanonicalWrite` implementation must encode lengths and
variant tags before their data so earlier values determine the shape of the
remaining writes. Callers distinguish schemas with a leading tag or version.
`Digest.hash_bytes` hashes raw bytes without framing. Digests contain 32 bytes.

## 4. Randomness

`SplitMix64` preserves the original seed and exposes the advancing cursor.
Its wrapping stream and inclusive u32 modulo reduction are frozen.
`derive_stream_seed` mixes the base, then XORs and mixes domain, a and b
individually. General `Rng` draws use a seeded 64-bit stream. Integer ranges
are half-open and empty ranges trap. Float draws are in [0, 1). The general
stream may change between releases.

## 5. Grids

Dimensions are u16. Compute their product in u64. `from_cells` requires exactly
that many row-major cells. `filled` rejects allocations above the portable
signed 32-bit byte limit with `TooLarge`. Blood allocation failure itself is
a runtime trap. A cell exists exactly inside both bounds. A zero-width row
is present and empty for every valid y. Hash width, height and the framed
cell sequence in that order.

## 6. Animation

`FrameAnimation` shows each entry for 1/fps seconds, repeats or finishes once.
`AnimationSequence` plays explicit frames, pauses, random pauses and FIFO
actions. Only random pauses draw from the caller's RNG, once on entry.
Durations must be finite and nonnegative. Random bounds must be ordered
and the result lies in [min, max], including possible rounding to max.
Frame lists and scripts cannot be empty.

Carry remaining time across steps. Hold the last reached frame during pauses,
actions and completion, including frames crossed in a single tick. Before
reaching a frame, return None. Ping-pong reverses at the outer frame steps,
skips duplicate endpoints and visits outside steps once per turnaround.
Once modes report completion only on the transition. Reset restores the start.

Nonpositive or nonfinite deltas advance nothing and draw nothing. Every
sequence tick clears the prior completion edge and actions. If subtraction
cannot reduce the timer, a repeating frame animation discards the remainder.
Repeating sequences allow one cycle of consecutive advances without time
progress, counting each frame and other step once, twice for ping-pong,
then discard the remainder.

## 7. Prediction

Ticks are u64. The step closure receives state, tick and input and returns
the next state. Acknowledging t supplies the state after t. History capacity
is fixed. A full history or a prediction at u64.MAX fails before stepping.
Reconciliation rejects acknowledgements ahead of prediction or behind
retained history without changing state. Discard acknowledged inputs and
replay the rest. Preserve the last two replay states for interpolation.
With no replay, preserve an agreeing sample and reset a corrected one to
rest. `Correction<V>` adds a scalar or vector offset (`f32`, `math.Vec2`, `math.Vec3`) to the current visible offset and
fades the sum linearly to exact zero over the configured duration.

`InputQueue` accepts offsets below capacity, keeps the first duplicate,
counts late arrivals and repeats the last consumed input on gaps, or returns
Missing before any receipt. `skip_to` only moves forward and discards passed
inputs without repeating them. Taking at u64.MAX stays there.

Snapshot capacity is at least three. `push` requires increasing ticks and
free space. `insert_recent` replaces equal ticks and retains the newest
capacity distinct ticks. Sample at now minus delay plus alpha, clamped below
one with NaN treated as zero. Return the earliest state before history.
Interpolate between adjacent snapshots with a fraction below one. At the
newest tick return its exact state. Beyond it, `sample` counts extrapolations,
uses the last pair up to the configured bound and holds there. With only one
snapshot or zero bound it holds the newest. It discards obsolete history.
`sample_with` never changes history or counters and extrapolates from the
newest state alone with elapsed ticks capped at the same bound.

## 8. Replay

SGLR v1 uses little-endian integers. In order, write

1. ASCII SGLR, byte 1, u32 UTF-8 tag length and tag bytes (at most 256).
2. Nonzero u32 Hz, u64 seed, u64 total steps and u32 run count.
3. Each run as nonzero u32 repetitions, u32 payload length and payload.
   Coalesce adjacent equal encodings. Tuple fields have u32 byte lengths.
4. A u32 checkpoint count followed by strictly increasing pairs of u64 step
   and 32 digest bytes. Steps are zero-based and below the total.

Reject truncation, trailing bytes, invalid tags, mismatched totals and
malformed inputs. Both directions limit steps to 10,000,000 and each payload
to 65,536 bytes. Charge the larger of payload length and input storage size
per expanded step against 64 MiB. Validate the entire structure and budget
before allocating expanded steps or checkpoints. Codecs own any nested
allocation limits. Playback requires a matching tag. Digest verification
returns false without a checkpoint, true on agreement and `ReplayDrift`
with step and both digests on disagreement.

## Acceptance

The [core fixtures](../pkg/core/core_tests.blood) and [replay bytes](../pkg/core/replay_tests.blood)
must agree with the Rust reference on native and wasm32, including 219 steps
and alpha bits 1,058,362,689 over the frozen 240 frames. Seeded sequences
and replay inputs must reproduce independently of frame pacing.
