# Lighting regression suite

Five self-contained 272-frame (60 Hz) scenes exercising dynamic GI, cascades, emitters, AO, and `move_origin`. No external assets required.

## Run checks & reproduce failures

```sh
# Build the native replay / profiling / validation binary:
BLOOD_CC="$PWD/scripts/sgl-cc" blood build lighting.main --release -o out/lighting

out/lighting --output out/lighting                        # 96x64 JSON metrics + bounds checks
out/lighting --hardware-ray-tracing --output out/lighting-rt
out/lighting --video --output out/lighting-replay         # 576x384 FFmpeg MP4s (via sgl.capture)
out/lighting --timing --output out/lighting               # 1080p GPU timestamps
```

Filter one scene with `--route door|floors|tunnel|demolition|streaming`.

Timing runs keep up to two frames in flight. When both are pending, the
replay waits for the older frame before recording another. It drains the
queue at the end of each route.

## Regression oracles

Measurement code: [`measure.blood`](measure.blood). Checks linear pre-tone-map RGB, exposure, AO visibility, reflections, and surface coverage:

| Route | Independent oracle |
| --- | --- |
| `door` | Exact double-precision CPU hemisphere ray integral of a rectangular emitter: closed divider blocks `> 50%` of open red and settles within 6 frames; open RGB within 1 stop/channel (`<= 10%` late red drift); spatial std-dev `< 20%`. |
| `demolition` | Static wall removal/rebuild + moving blocker: rooms reach `>= 90%` of late open mean within 6 frames of opening and `<= 10%` within 6 frames of closing; spatial std-dev `< 20%`; unshadowed `upper_wall` strips `<= 1%` RMS / `<= 5%` jump; shadowed `lower_error` `<= 10%` jump. |
| `floors` | Dark storey receives `<= 75%` of unobstructed open-storey direct red across camera motion. |
| `tunnel` | Road brightens (`> 2x`) and automatic exposure drops exiting roof shadow; metallic floor strip reflects the red emitter panel. |
| `streaming` | Unload red room, `move_origin` by 32,768 m, load blue room at frame 160; correct bounce colour arrives on frame 1 of each room without scroll dropouts. |

## Enabling voxel GI

Set the primary view's `Settings.dynamic_gi` to `.Low`, `.Medium`, `.High` or `.Preset` with scene ray data enabled. Clipmaps follow its camera automatically. Moving blockers and emitters need `Mobility.MovingStructure`. Lighting updates on the first frame, including after a teleport. Set `camera_cut` for temporal effects.
