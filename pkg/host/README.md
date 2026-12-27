# sgl.host

Pull-based native GPU and window host for Blood games
on macOS (Metal + AppKit), Linux (Vulkan 1.3 + X11), and Windows (Direct3D 12 or Vulkan 1.3 + Win32).

`sgl.host` lets **Blood's `pub fn main()` own the application loop directly**,
avoiding per-game Objective-C/C host boilerplate, `--emit staticlib`,
`std.hot.box_*` handles, and Blood 0.0.22's static-archive framework workaround
for `sgl.audio` and `sgl.input`.

> **Backends:** `scripts/sgl-cc` defaults to the direct native backend on each
> OS: Metal 3 ([`tools/metal`](../../tools/metal/)) on macOS, Vulkan 1.3
> ([`tools/vulkan`](../../tools/vulkan/)) on Linux, and Direct3D 12
> ([`tools/d3d12`](../../tools/d3d12/)) on Windows (or set `SGL_BACKEND=vulkan`
> on Windows for direct Vulkan, or `SGL_BACKEND=wgpu` anywhere for the Rust
> `wgpu 30` fallback). All implement the exact same `sgl_*` / `sgl_host_*` C ABI.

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

## Relative mouse input

Call `win.set_cursor_locked(true)` while focused. Use `PointerMove.dx` and
`dy` for relative motion while the cursor is hidden. Check
`win.is_cursor_locked()` for the actual state. An unavailable X11 grab or
a request while unfocused leaves the window unlocked. Each transition queues
`Event.PointerLockChanged { locked }`. Release with `win.set_cursor_locked(false)`.
Focus loss and close also restore the cursor. Regaining focus requires a new request.

## Headless / Offscreen GPU

Use `sgl.host.Gpu.open_headless()` for offline captures, benchmarks, and CI
renders without opening a window:

- Enables all optional `sgl.r3d`, `fidelity`, and `post_fx` device features
  supported by the adapter and requests full adapter limits.
- Installs `deviceLost` and `uncapturedError` callbacks on a per-host atomic
  flag (never panicking on normal `Destroyed` teardown).
- `encoder_submit` reports whether submission took place independently
  of post-submit GPU health errors so `sgl.r3d` frame settlement stays exact.
- Includes a 4-slot async `TimingRing` (`init_timings`, `poll_timings`,
  `acquire_timing`, `submit_timing`, `read_timing`) for Metal GPU pass timings.

## Building Native Binaries with `scripts/sgl-cc`

Add `Dep { name: "sgl.host", allow_ffi: true }` to your app's `package.blood`
and compile directly with `blood build` using [`scripts/sgl-cc`](../../scripts/sgl-cc):

```sh
BLOOD_CC="$SGL_BLOOD/scripts/sgl-cc" blood build my_game.main --release -o out/my_game
```

On macOS, `scripts/sgl-cc` defaults to Direct Metal (`libsgl_metal.a` and
`libsgl_wgsl.a`). The build expects the Slang SDK in `$SGL_BLOOD/.local/slang`
or `$SGL_SLANG_ROOT`. Set `SGL_BACKEND=wgpu` to use the Rust wgpu backend
(`libsgl_wgpu.a`) instead.

Run the event tests with `BLOOD_CC="$PWD/scripts/sgl-cc" blood test sgl.host`
from the repository root to link the selected native backend.

Because `blood build` produces a normal executable (not `--emit staticlib`),
`sgl.audio` and `sgl.input` link their macOS frameworks natively with no
manifest staging hacks.

Keep `sgl.host` in your executable/app package only — library packages continue
to link [`sgl.gpu_mock`](../gpu_mock/README.md) in `test_deps` for zero-GPU
`blood test` runs.
