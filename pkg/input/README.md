# sgl.input

Poll gamepads from the game's event loop. The game chooses players, focus
policy, bindings and dead zones. No renderer or Steam session is required.

## Native (macOS, Linux, Windows)

Grant the dependency `allow_ffi: true` and provide `sgl.input.Driver` at
the root. Keep the owner on the main thread. Create it once, poll each frame
even when unfocused, and release it before the event loop stops.

- **macOS (`macos.m`):** `GameController` + `CoreHaptics` (macOS 11.3+).
- **Linux (`linux.c`):** Linux `evdev` (`/dev/input/event*` + `inotify` hotplug) + `FF_RUMBLE` force feedback.
- **Windows (`win32.c`):** XInput (`xinput1_4.dll` / `xinput9_1_0.dll`) + dual-motor rumble.

```blood
provide { sgl.input.Driver } {
    let pads = sgl.input.Gamepads.open_native()?
    for event in pads.poll() {
        // Process one frame's transitions in order.
    }
    for pad in pads.gamepads() {
        let up = pad.value(.LeftStickY)
        // Use pad.id to associate this state with a player.
    }
    pads.release()
}
```

Blood 0.0.26 requires pure trait methods. The native entry point returns
`NativeGamepads`, which owns a [`NativeBackend`](native.blood). Its operations carry the required service effect and use
the same state machine as `Gamepads.with_backend(...)`. Opening off the main
thread fails with `Error.MainThreadRequired`. Unsupported hosts return
`Error.Unsupported`.

## Browser

Create `Gamepads.with_backend(BrowserGamepadBackend.new())` and one
`createBrowserGamepads({ sample, disconnect })` from [web.mjs](web.mjs).
The application owns the Wasm bridge.

1. Call the JS host's `poll()` each frame. Forward `sample(index, name,
   buttons, axes, canRumble)` to `pads.backend.sample` synchronously. Copy
   the 17 button bytes as booleans and six floats into a `BrowserSample`.
   The arrays are reused. Forward `disconnect(index)` to
   `pads.backend.disconnect(index)`.
2. Call `pads.poll()`. The browser may hide controllers until interaction
   with a focused page. The first sample establishes a baseline.
3. After `pads.set_rumble(id, rumble)`, drain `pads.backend.next_rumble()`
   immediately. For each command call `host.rumble(index, strong, weak,
   durationMs)` with nanoseconds divided by 1,000,000. For a stop call
   `host.rumble(index)`. Blood reports queue acceptance. JS reports whether
   the actuator accepted the call synchronously.
4. Call `host.release()` before `pads.release()` to reset running actuators
   and remove the disconnect listener while the bridge is still valid.

See the [input contract](../../specs/input.md) for control ranges and lifetime.
