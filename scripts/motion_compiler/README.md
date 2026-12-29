# Offline motion compiler

Build 60 Hz locomotion databases, actions and optional neural weights for
[`sgl.anim`](../../pkg/anim/README.md#motion-matching-and-actions). Compilation
only reads local files. Games need no Python packages.

## Compile the included example

Use Python 3.11+ with NumPy and SciPy. These commands run from the
repository root using uv. If the Python packages are already cached, set
`UV_OFFLINE=1` to keep uv offline too.

```sh
tools=scripts/motion_compiler
uv run --with numpy --with scipy python -B "$tools/compile.py" "$tools/example_kaze_manifest.json"
```

The [sample rig](fixtures/ATTRIBUTION.txt) contains just Kaze’s 22 body
joints, their Root parent and three clips. Idle, Walk and their mirrors
supply 464 in-place locomotion frames. The Cast action has a test warp
window from tick 2 to 20 and a ballistic flight on ticks 5–14. At tick 20
the actor reaches the destination returned by `CharacterHooks.warp_target`.

The compiler writes to `out/motion/kaze`. Keep the emitted
`ATTRIBUTION.txt` and `provenance.json` with the assets. The
[Blood playback example](../../examples/motion_playback) binds the rig
and plays the compiled locomotion and action.

```sh
blood build motion_playback.main -o out/motion_playback
out/motion_playback
```

| Output | Load in Blood |
| --- | --- |
| `locomotion.sgmm` | `sgl.anim.MotionDatabase.from_bytes(bytes,22)?` |
| `cast.sgmt` | `sgl.anim.MotionTake.from_bytes(bytes,22)?` then `actor.play(take)?` |
| Optional [`transition.sgtn`](#train-in-betweens) | `sgl.anim.MotionTransitionModel.from_bytes(bytes)?` then `actor.with_transition_model(model)?` |

`qa_report.json` measures decoded locomotion. Duration sums frame
intervals per take. Slip measures horizontal movement of one sole point
in mm per tick when the same foot exceeds 0.65 support on both samples.
Penetration uses the lowest of six probes. Speed and yaw histograms count
consecutive intervals, including bins below and above the listed edges.

Run the same compiler from a game root with a local recipe.

```sh
uv run --with numpy --with scipy python -B /path/to/sgl-blood/scripts/motion_compiler/compile.py art/motion.json --out out/motion
```

The manifest argument and explicit `--out` use the caller’s working
directory. Relative paths inside the recipe, including `output`, also
use that directory unless you pass `--base-dir DIR`. Run later trainers
and the packer from the same base directory.

## Compile captured takes

[example_100style_manifest.json](example_100style_manifest.json) retargets
Ian Mason’s 100STYLE Neutral ID, FW, FR, BW, BR, SW, SR and TR1 recordings
to Kaze. It uses local BVHs and Frame_Cuts.csv under `.local/mocap/`,
keeps Cast grounded and writes to `out/motion/kaze-100style`.

To download missing files explicitly, run
`python3 scripts/motion_compiler/fetch_100style.py` with curl installed.
The [fetcher](fetch_100style.py) uses [the author’s BVH links](https://www.ianxmason.com/100style/)
and checks the header and pinned SHA-256 of every file, including cache
hits. To use a different cache, pass `--cache DIR` and change `path` and
`cuts` in the recipe. Once the recordings are available, compile locally.

```sh
tools=scripts/motion_compiler
uv run --with numpy --with scipy python -B "$tools/compile.py" "$tools/example_100style_manifest.json"
```

## Recipe

Start from [example_kaze_manifest.json](example_kaze_manifest.json).
Keep unused operation maps empty and use an empty array for no transitions.

- `target` names the GLB source that defines the rest pose. `joint_names`
  lists hips first, then direct child chains in parent-before-child order.
  `mirror_pairs` lists zero-based index pairs. Supply left then right
  `ankles`, knee flexion axes in parent space (`knee_axes`) and ankle-local
  heel, ball and toe offsets in metres (`sole`). `MotionFoot` expects these
  probes in shoe space. Multiply each by the inverse of `ankle_from_shoe`
  to convert from ankle space. The Kaze fixture uses identity rotation,
  half-width 0.043 m and clearance 0.003 m.
- Each entry in `sources` declares its rights as described below.
  `clips` maps unique output labels to GLB animation names or BVH
  recording codes. Omit it for a rig or credit alone. `map` lists donor
  joint names in target order or names a list in top-level `maps`.
  It defaults to the target names. Use `scale` for travel and hip
  translation and `align_floor` to adjust vertical bias.
- GLBs use TRS nodes, dense float LINEAR or STEP tracks, positive uniform
  scale, +Y up and +Z forward. `path` supplies the rest basis, optionally
  from the first sample of `reference`. A separate `motion` GLB can supply
  the tracks. Name a `root` node for travel and continuous yaw. Otherwise
  the root stays in place. `turns` maps turning-frame clip labels to degrees.
- For BVH, `{}` in `path` expands to the recording code and `{style}`
  to the style. Use XYZ positions in centimetres and intrinsic rotations
  at a multiple of 60 Hz. `cuts` selects the `style` row in Frame_Cuts.csv
  with zero-based, stop-exclusive ranges. For a leading calibration pose,
  set `t_pose` to true. Without cuts that also skips the first frame.
- `actions` removes named clips from locomotion. For example,
  `"jump": {"warp": [0, 30], "airborne": [[5, 25]], "ballistic": true}`
  warps through frame 30, omits contacts on frames 5–24 and fits a
  gravity arc between the surrounding grounded samples. All indices
  refer to the resampled take. Use `{}` for a normal grounded action.
- `stride` scales root Z per clip. `cycles` sets straight loop repetition
  counts. `cadences` lists speed factors for those loops. `curves` lists
  yaw rates in degrees per second. `transitions` pairs outgoing and
  incoming labels for phase matching and inertial blending. Each
  `postures` entry names a new variant with a base `clip` and `offsets`
  mapping upper-body joints to parent-space rotation vectors in degrees.

Supply at least one grounded locomotion take with 37 or more samples.
The compiler processes idle first, then remaining variants in order,
each followed by its mirror. It repairs single-tick spikes, locks rolling
sole contacts and solves leg IK before deriving features. The in-place example
uses Idle and Walk. For actual travel, use a GLB with a root track or
the [capture recipe](#compile-captured-takes).

For another offline pass call
`compile_manifest(config, augmenters={"label": ("walk", plugin)})`.
Implement [OfflineAugmenter](synthesis.py) with sources for all additional
code, data and weights, a JSON transformation description and an
`augment` method returning a new take.

## Rights and distribution

Establish rights before adding any source. The compiler audits declarations
before reading clips, including optional cached inputs and augmenters.
It cannot authenticate claims. Each source needs a unique `name`,
`creator`, HTTP(S) `source_url`, `license`, `modifications` and `version`
or `commit`. A file input can use its content hash as the version.
Use only [accepted identifiers](provenance.py). Supply `notice_file` for
software licences and retain any additional notices there. CC BY and CMU
sources also require explicit `attribution`.

[The 100STYLE Dataset — Ian Mason](https://zenodo.org/records/8127870)
is [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Preserve
the credit, source, licence link and description of changes. Apply no
additional restrictions. For [CMU](https://mocap.cs.cmu.edu/) conversions,
retain the required acknowledgment, conversion credit and terms.

Ship `ATTRIBUTION.txt` and `provenance.json` alongside derived motion and
[other required notices](../../THIRD_PARTY_NOTICES.txt).
The record includes active sources, versions, hashes, preparation steps,
joint order, take labels and output bindings.

## Train in-betweens

Use a compiled 60 Hz SGMM file with its adjacent `provenance.json`.
Supply zero-based left thigh, shin and ankle columns followed by the
same three on the right. The pelvis is column zero. Train on the Kaze
example from the repository root.

```sh
uv run --with numpy --with scipy python -B scripts/motion_compiler/train_transitions.py \
    out/motion/kaze/locomotion.sgmm --legs 14 15 16 18 19 20 \
    --out out/motion/kaze/transition.sgtn
```

For additional actions, pass names of GLB sources in the compiled record.
The Kaze fixture's UAL1 entry is a credit only. The biped example supplies
both libraries for `--actions UAL1 UAL2`. Run from the compiler's working
directory with the credited donor, motion and target GLBs available.
The trainer verifies their hashes and reads all eligible animations in
each library, including those without an exported action.
Use `--hold-out Jump Punch` to keep those entire families (the text
before the first underscore) and their mirrors for evaluation.

The trainer sets the final tenth of each database take aside before
sampling 5–12 tick gaps. It works relative to each outgoing rotation.
Two residual functions vanish at ticks 0, 1, N−1 and N. The network
learns how much of each boundary velocity deviation to use in each
function, sharing the same layers across joints. A channel moving at
constant velocity receives no residual.

With `--actions`, the verified target rig also supplies an offline contact
loss for locomotion and actions. For a recorded support score above 0.65,
fit the world position of the lowest heel, ball or toe. Fit displacement
between consecutive loaded samples only while the same point supports
the foot. This allows a pivot or toe-off. The fit linearizes forward
kinematics at the recording and adds both feet’s gradients at the pelvis.
Database-only training still works without a target GLB and fits pose alone.

The report compares reconstructed ticks 2–10 of twelve-tick gaps with the
recordings. With the rig it evaluates the capped prediction using full
forward kinematics and the recorded root. `mean_support_mm` measures
position error. `mean_support_step_error_mm` measures error in displacement
per tick. Both include intentional motion in the reference, so they measure
reconstruction accuracy. Check actual cuts, sliding and terrain in game.
Keep the JSON record and the input credits with distributed weights.

SGTN v2 uses little-endian values without padding. The header is ASCII
`SGTN`, u16 version 2, u16 joint count J and six u16 leg columns. The
remaining values are f32. First come means and scales for the 17 + 15J
inputs, then a dense layer with 16 outputs. Each channel combines these
16 pose features with nine local measurements in a shared 25→32→32→4
network. Each layer stores output-major weights then biases. All layers
except the final one use tanh. See
[the runtime](../../pkg/anim/motion_transition.blood).

## Generated biped packages

### Exercise the packer with local clips

For a small CPU training run, add biped roles to the Kaze recipe and repeat
Walk to supply enough foot plants for both training and evaluation. This
exercises the workflow with in-place motion. Use longer, independent
recordings to evaluate motion quality.

```sh
tools=scripts/motion_compiler
out=out/motion/kaze-biped
python3 - <<'PY'
import json
from pathlib import Path

recipe = json.loads(Path("scripts/motion_compiler/example_kaze_manifest.json").read_text())
recipe["output"] = "out/motion/kaze-biped"
recipe["cycles"] = {"walk": 16}
recipe["sources"][0]["modifications"] += " Repeated Walk for gait training."
recipe["biped"] = {
    "spine": [0, 1, 2, 3, 4, 5],
    "left_arm": [6, 7, 8, 9],
    "right_arm": [10, 11, 12, 13],
    "left_leg": [14, 15, 16, 17],
    "right_leg": [18, 19, 20, 21],
    "half_width": [0.043, 0.043],
    "ankle_from_shoe": [[0, 0, 0, 1], [0, 0, 0, 1]]
}
path = Path(recipe["output"]).with_suffix(".json")
path.parent.mkdir(exist_ok=True, parents=True)
path.write_text(json.dumps(recipe, indent=2))
PY
uv run --with numpy --with scipy python -B "$tools/compile.py" "$out.json"
uv run --with numpy --with scipy python -B "$tools/train_transitions.py" "$out/locomotion.sgmm" --out "$out/transition.sgtn"
uv run --with numpy --with scipy python -B "$tools/controllers.py" "$out"
uv run --with numpy --with scipy python -B "$tools/train_actions.py" "$out" cast
uv run --with numpy --with scipy python -B "$tools/pack_biped.py" "$out" --include refine actions
```

Load `out/motion/kaze-biped/biped.sgbp` with the supplied rig. The package
contains gait, transition, refinement and one named action, `cast`.
The playback example always reads the [base Kaze outputs](#compile-the-included-example)
from `out/motion/kaze`. Keep those files when testing a trained controller.

```sh
out/motion_playback out/motion/kaze-biped/biped.sgbp
```

### Train a second rig with capture data

[example_biped_manifest.json](example_biped_manifest.json) uses the same
Neutral recordings as the [capture recipe](#compile-captured-takes) and the
Quaternius [Universal Animation Library 1](https://quaternius.itch.io/universal-animation-library)
and [Library 2](https://quaternius.itch.io/universal-animation-library-2)
Standard packs. Extract the packs under `.local/mocap/ual1` and
`.local/mocap/ual2`. Each needs `License.txt` and both GLBs under
`Unreal-Godot/`, for example `UAL1_Standard.glb` and `UAL1_Standard_RM.glb`.
The first pack supplies the target rig.

```sh
tools=scripts/motion_compiler
out=out/motion/biped
uv run --with numpy --with scipy python -B "$tools/compile.py" "$tools/example_biped_manifest.json"
uv run --with numpy --with scipy python -B "$tools/train_transitions.py" "$out/locomotion.sgmm" \
  --actions UAL1 UAL2 --hold-out Jump Punch Farm Slide Sword --out "$out/transition.sgtn"
uv run --with numpy --with scipy python -B "$tools/controllers.py" "$out"
uv run --with numpy --with scipy python -B "$tools/train_actions.py" "$out" punch roll strike recover
uv run --with numpy --with scipy python -B "$tools/gestures.py" "$out"
uv run --with numpy --with scipy python -B "$tools/footwork.py" "$out"
uv run --with numpy --with scipy python -B "$tools/pack_biped.py" "$out" --include footwork gestures actions
```

Gait and transition weights are required. For each optional component,
omit its trainer and its `--include` entry together. Add `refine` to include
the upper-body denoiser from `controllers.py`. Footwork needs additional
[100STYLE recordings](footwork_sources.json) under `.local/mocap`.
Pass `--fetch` to `footwork.py` only to download missing recordings
explicitly. The trainer checks each recording against its pinned hash.

### Map another character

Use metre units and direct child chains. Supply the 22 joint indices
for hips through head, each shoulder through hand, then each thigh through
toe. Keep every donor map aligned with the declared `joint_names` order.
Use the emitted order in `provenance.json` at playback. Recompile and
retrain for changes to bone lengths, joint frames or the action set.

`biped` maps column indices before training. Declare shoe-local +Z forward.
By default the rest shoes face model +Z. For turned-out shoes supply
`biped.ankle_from_shoe` as two XYZW unit rotations. Omit `sole` and
`biped.half_width` to measure skinned footwear using dense float positions,
weights and inverse binds. Check the measured probes against the mesh.
For ambiguous shoes, supply three ankle-local points (heel, ball and toe)
shared by both feet or one triple per side, plus two half-widths in metres.
`biped.stance` optionally specifies the two relaxed ball anchors in the
local ground plane. The input character must use metre units.

`pack_biped.py` writes SGBP, version byte 2, then seven sections with u32
little-endian byte lengths. They contain the UTF-8 rig and action profile,
gait, SGTN transition, refiner, gesture, footwork and action weights.
Omitted optional sections have length zero. Retain the trainer reports
listed at packaging, `ATTRIBUTION.txt` and `provenance.json`. Each
trainer records its source transformations and evaluation. The Blood
runtime needs the resulting package and compatible rig. Load the package
with [`sgl.anim.biped.Model.from_bytes`](../../pkg/anim/README.md#generated-bipeds).

## Named actions

Train named moves from compiled SGMTs with `train_actions.py OUT punch roll strike recover`
or use `train_actions.py OUT --library actions.json` with a game-owned array.
Keep the recipe outside OUT, which receives a training report named `actions.json`.
For example, with the two Quaternius libraries, use this recipe.

```json
[
  {"name":"punch"},
  {"name":"evade","take":"roll","exit":60,"travel_end":52},
  {"name":"strike","grip":{"mode":"relative","keys":[[0,0,0,0,0],[12,1,0.7,0.17,0.08],[25,0,0,0,0]]}},
  {"name":"recover"}
]
```

- `name` must be unique. `take` defaults to that name. `exit` and `travel_end`
  are zero-based ticks for early handoff and end of travel. Flight intervals
  and warp windows follow the compiled take. The trainer keeps a root curve
  for turns, sideways, vertical or backward motion. Ordinary forward travel
  uses learned speed. Root curves follow the source at authored times.
- Each grip key supplies tick, weight, pitch in radians, reach and height
  in shoulder-relative metres. `relative` blends pitch and offsets height.
  `absolute` blends height and adds an unwrapped pitch contribution to the
  weighted-down carry, allowing a complete flip.
- For a target GLB with extra animated channels add e.g.
  `"details":{"clip":"Spell","bones":["Index1"],"morphs":[["Face","Smile"]]}`.
  Use named parented bones outside the 22 body roles and named morphs.
  The trainer samples local rotations and linear or stepped weights from the
  verified target at 60 Hz and fits each action only to its own channels.
  For custom timing, use `train(takes, slots, example, details)`. Return
  features and body targets from `example(index,take,context)`. Give each
  supervised slot a callback from selected feature rows to XYZW and morph
  targets in declaration order, with `None` for unsupervised slots.
- SGBP v2 packs consecutive groups of three into independent KZA1 networks
  in the final section. Each starts with a little-endian u32 byte length.
  Each bank has three local inputs for action identity and at most 4096
  additional detail values, concatenated in slot order. Keep sources and
  reports for every bank. To migrate v1 retrain actions and rerun the packer.
  Existing gait, gesture, footwork and transition weights can be reused.

### SGMT v1 action layout

Each `<label>.sgmt` uses little-endian fields without padding at 60 Hz.

| Section | Fields |
| --- | --- |
| Header | ASCII SGMT, u16 version 1, u16 joints J, u32 frame count, u32 window flag |
| If window flag 1 | u32 start, u32 end with start < end < frame count |
| Each frame | f32 root X Y Z yaw, f32 hip X Y Z, u8 contacts flag |
| If contacts flag 1 | f32 left and right support, each in [0,1] |
| End of each frame | J unit f32 XYZW quaternions in database order |

Both flags accept 0 or 1. A zero contacts flag means no floor queries.

## Tests and origin

```sh
PYTHONDONTWRITEBYTECODE=1 uv run --with numpy --with scipy --with pytest pytest -q -p no:cacheprovider scripts/motion_compiler/tests
```

The Python suite runs entirely on [local inputs](fixtures/ATTRIBUTION.txt).
It compares 220 feature rows against the original SGL database, exercises
the compiler and action trainer together, and measures contact correction,
leg IK, retiming, mirroring and transition accuracy. No capture download or
separate SGL checkout is required.

Adapted from [SGL’s offline motion compiler](https://github.com/stevepryde/sgl/tree/db55281795e2ef4ad84009b13f1b78a412b42970/scripts/motion_compiler)
under the [SGL licence](../../LICENSE). Steve Pryde’s original
`sgl-tech/art/motion_compiler` revision
`398b2a00585a457e2c47b07e5da9623aa07b120be878dd7be4ab8e8c18a75e2c`,
biped trainers at `2373218` and action details at `b3267c7` are covered
by the [sgl-tech MIT notice](../../pkg/anim/LICENSE-sgl-tech.txt).
