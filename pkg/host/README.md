# sgl.host

Pull-based native GPU (`tools/wgpu`, `wgpu 30`) and window host for Blood games
on macOS (Metal + AppKit).

`sgl.host` lets **Blood's `pub fn main()` own the application loop directly**,
avoiding per-game Objective-C/C host boilerplate, `--emit staticlib`,
`std.hot.box_*` handles, and Blood 0.0.22's static-archive framework workaround
for `sgl.audio` and `sgl.input`.

> **Switch-back note (`wgpu-native`):** `sgl.host` links [`tools/wgpu`](../../tools/wgpu/README.md)
> (`libsgl_wgpu.a`, built on Rust `wgpu 30`) because `wgpu-native` v29.0.1.1 does
> not expose BLAS/TLAS acceleration-structure C symbols, `ExperimentalFeatures`,
> or MetalFX HAL interop. The `sgl.gpu.Driver` C ABI (`pkg/gpu/driver.h`) is
> backend-agnostic so `sgl-blood` can switch back to `wgpu-native` whenever full
> ray-query / bindless / subgroup support lands upstream.

## Quickstart (Pure Blood `main`)

```blood
namespace my_game

pub fn main() -> u8 needs { sgl.host.Native, sgl.gpu.Driver } {
    provide { sgl.host.Native, sgl.gpu.Driver } {
        let win = sgl.host.Window.open(sgl.host.WindowConfig {
            title: "My Game", width: 1280, height: 720
        }) ?? return 1
        defer { sgl.host.Window.release(move win) }

        let events: Vec<sgl.host.Event> = []
        let running = true
        while running {
            events.clear()
            win.poll_events(mut events, 0.0)
            for ev in events {
                if ev is .CloseRequested { running = false }
            }
            match win.begin_frame() ?? break {
                .None => {}
                .Some(frame) => {
                    // Record sgl.r3d / sgl.r2d / sgl.velox into frame.encoder & frame.target_view
                    let res = win.end_frame(move frame, true)
                    // Settle renderer with res.was_submitted()
                    if !res.is_ok() { running = false }
                }
            }
        }
        0
    }
}
```

## Headless / Offscreen GPU

Use `sgl.host.Gpu.open_headless()` for offline captures, benchmarks, and CI
renders without opening a window:

- Enables all optional `sgl.r3d`, `fidelity`, and `post_fx` device features
  supported by the adapter and requests full adapter limits.
- Installs `deviceLost` and `uncapturedError` callbacks on a per-host atomic
  flag (never panicking on normal `Destroyed` teardown).
- `encoder_submit` reports whether `wgpuQueueSubmit` actually ran independently
  of post-submit GPU health errors so `sgl.r3d` frame settlement stays exact.
- Includes a 4-slot async `TimingRing` (`init_timings`, `poll_timings`,
  `acquire_timing`, `submit_timing`, `read_timing`) for Metal GPU pass timings.

## Building Native Binaries with `scripts/sgl-cc`

Add `Dep { name: "sgl.host", allow_ffi: true }` to your app's `package.blood`
and compile directly with `blood build` using [`scripts/sgl-cc`](../../scripts/sgl-cc):

```sh
BLOOD_CC="$SGL_BLOOD/scripts/sgl-cc" blood build my_game.main --release -o out/my_game
```

`scripts/sgl-cc` builds and caches `libsgl_wgpu.a` from [`tools/wgpu`](../../tools/wgpu/)
(which bundles `wgpu 30`, `sgl-wgsl` shader validation, and MetalFX interop
into one static archive with no external `wgpu-native` download required).
Because `blood build` produces a normal executable (not `--emit staticlib`),
`sgl.audio` and `sgl.input` link their macOS frameworks natively with no
manifest staging hacks.

Keep `sgl.host` in your executable/app package only — library packages continue
to link [`sgl.gpu_mock`](../gpu_mock/README.md) in `test_deps` for zero-GPU
`blood test` runs.
