# sgl.host

Pull-based native GPU and window host for Blood games
on macOS (Metal + AppKit), Linux (Vulkan 1.3 + X11), and Windows (Direct3D 12 or Vulkan 1.3 + Win32).

`sgl.host` lets **Blood's `pub fn main()` own the application loop directly**,
avoiding per-game Objective-C/C host boilerplate, `--emit staticlib`,
`std.hot.box_*` handles, and Blood 0.0.29's static-archive framework workaround
for `sgl.audio` and `sgl.input`.

> Native Windows Blood uses [Direct3D 12](#windows-x64-with-direct3d-12).
> The `scripts/sgl-cc` shell wrapper defaults to [Metal 3](../../tools/metal/)
> on macOS and [Vulkan 1.3](../../tools/vulkan/) on Linux. It also supports
> Direct3D 12 and `SGL_BACKEND=vulkan` with MinGW on Windows. All backends
> implement the same `sgl_*` / `sgl_host_*` C ABI.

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

- Query device limits for optional features such as hardware ray tracing.
- Check `Gpu.has_error()` for errors reported by the backend.
- `encoder_submit` reports whether submission took place independently
  of post-submit GPU health errors so `sgl.r3d` frame settlement stays exact.
- Includes a 4-slot async `TimingRing` (`init_timings`, `poll_timings`,
  `acquire_timing`, `submit_timing`, `read_timing`) for GPU pass timings
  when the adapter supports timestamps.

Call `submit_timing` immediately after submitting the matching encoder.
`Gpu.wait_timing()` waits for the oldest marked submission and leaves its
sample for `read_timing` or `read_timing_into`. It returns false on an empty
ring or GPU error. Use `Gpu.poll(true)` to flush uploads and wait for the
entire queue.

## Building native binaries

Add `Dep { name: "sgl.host", allow_ffi: true }` to your app's `package.blood`.
[Build your game](../../docs/getting-started.md#building-a-game) with Blood.
Use the host and shaders from your local SGL checkout. The game caches
generated files under its own `out/` directory.
The host library embeds the selected shader pack, so the
executable needs no shader directory. Native games load the Slang compiler when they
create pipelines from Slang. Set `SGL_SLANG_LIB` to the compiler library's
absolute path if it is installed outside the default search locations.

### Windows x64 with Direct3D 12

Use the native Windows Blood release, PowerShell 7.4+, Visual Studio C++
Build Tools with a Windows 11 SDK, LLVM on `PATH`, Slang and SPIRV-Cross.
Run these commands from the SGL checkout
in the same PowerShell session.

```powershell
.\tools\d3d12\build.ps1
blood build host_smoke.main --release -o out\host_smoke.exe
.\out\host_smoke.exe
```

[`build.ps1`](../../tools/d3d12/build.ps1) loads the x64 developer environment,
builds Direct3D 12 and SPIRV-Cross into `sgl_native.lib`, adds it to `LIB`,
and puts the Slang and DXC libraries on `PATH`. For a game in
another checkout, run the script by path, then build your game's entry point
with `blood build`. Leave `BLOOD_CC` unset. When distributing the executable,
include the matching x64 `slang-compiler.dll`, `dxcompiler.dll` and `dxil.dll` beside it.
Set `SGL_D3D12_WARP=1` to request Microsoft's software adapter directly.
Set `SGL_D3D12_VALIDATION=1` to require the debug layer supplied by
Windows Graphics Tools. Both switches are read when the host opens.

### macOS and Linux with `scripts/sgl-cc`

Compile directly with [`scripts/sgl-cc`](../../scripts/sgl-cc).
Linux defaults to Vulkan 1.3. Set `SGL_VK_VALIDATION=1` to require
the Khronos validation layer and report validation errors through the host.

```sh
BLOOD_CC="$SGL_BLOOD/scripts/sgl-cc" blood build my_game.main --release -o out/my_game
```

On macOS, `scripts/sgl-cc` defaults to Direct Metal (`libsgl_metal.a`).
Both backends build with the Slang SDK in `$SGL_BLOOD/.local/slang`
or `$SGL_SLANG_ROOT`.

Run the event tests with `BLOOD_CC="$PWD/scripts/sgl-cc" blood test sgl.host`
from the repository root to link the selected native backend.

Because `blood build` produces a normal executable (not `--emit staticlib`),
`sgl.audio` and `sgl.input` link their macOS frameworks natively with no
manifest staging hacks.

Keep `sgl.host` in your executable/app package only — library packages continue
to link [`sgl.gpu_mock`](../gpu_mock/README.md) in `test_deps` for zero-GPU
`blood test` runs.
