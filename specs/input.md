# Controller input

## Backends

The game supplies the window loop or browser frame callback. It continues to
poll during focus loss and decides which events to act on. SGL handles no
player assignment, game actions or dead zones.

macOS 11.3+ uses Game Controller and Core Haptics on the main thread. Owners
share background monitoring and restore its prior value on the last release.
Each removes only handlers it still owns. Browser hosts use the standard Web
Gamepad mapping. Native evdev and XInput are pending in
[#4](https://github.com/stevepryde/sgl-blood/issues/4).

## Controls and polling

South, East, West and North denote face positions. D-pad directions, stick
clicks, Select, Start and Mode are digital. LeftTrigger and RightTrigger
buttons are shoulders. LeftTrigger2 and RightTrigger2 are digital lower
triggers, also exposed through LeftTrigger and RightTrigger axes.

Sticks range from −1 to 1 with positive Y up. Trigger travel ranges from
0 to 1. Values clamp to range and non-finite values and signed zero become
positive zero. The platform may apply a dead zone. SGL adds no filtering.

Poll returns a borrowed slice of ordered events. Consume it before mutating
the owner. The update and event vectors retain storage across frames for
bursts up to their warmed capacities. A press followed by a release in the
queue produces both events. Browser snapshots cannot observe a tap that
begins and ends between samples.

## Connections

Each connection has a fresh session-local ID. Names are display metadata.
Ignore duplicate connections, repeated presses, unmatched releases and
input for missing IDs. Report earlier input before Disconnected, remove all
held state, and discard that ID. Ignore callbacks from old connections.

On macOS, discover existing and newly connected extended gamepads. Follow
Connected with held buttons, stick positions and nonzero trigger travel.
In the browser, compare subsequent samples with the initial snapshot.
Browser indices can be sparse and reused. A disconnect invalidates queued
rumble for the slot. Optional controls contribute no synthetic presses.

## Rumble

Strong and weak control low and high frequency respectively. Each finite
magnitude clamps to 0 through 1. Non-finite values become zero. A nonpositive
duration or two zero magnitudes stops playback. A new request replaces the
old one. The platform ends playback within five seconds even if polling
stalls. Disconnect and owner release also stop playback.

Core Haptics starts engines on demand. Use separate left and right handles
when available, otherwise play the greater intensity on the default locality.
An absent controller or unsupported actuator returns false. The browser
adapter queues a command for a known capable slot. The host calls
`playEffect("dual-rumble", ...)` or `reset()` and absorbs asynchronous
rejections. See the [host integration](../pkg/input/README.md).

## Acceptance

Exercise ordered transitions, held state, slot reuse, numeric bounds and
buffer retention with synthetic input. The native smoke test opens, polls,
rejects an unknown rumble target and releases. Physical validation requires
a controller, a running window loop, focus changes, hot-plug, and checking
motor replacement and expiry while polling is paused.
