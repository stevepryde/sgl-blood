# sgl.audio

Use `AudioEngine.headless()` for simulation and `AudioEngine.offline(rate)`
to render stereo PCM. Both expose the same clip registry, listener, emitters,
one-shots and buses. Neither constructor opens a device or needs a service.

```blood
let e = sgl.audio.AudioEngine.offline(48000)
let clip = e.load_pcm("pulse", [0.5, -0.25, 0.125, 0.0], .Mono, 48000)?
let accepted = e.play_oneshot(clip, 1.0)
let out: [f32; 512] = [0.0; 512]
if accepted { e.render_frames(mut out) }
e.update(256.0 / 48000.0)
```

Use `load_clip(name, bytes)` for WAV. A failed decode still registers the
name, but playback returns false. A failed `load_pcm` leaves the old clip
intact. To play a portion, use `r#region: .Some(sgl.audio.ClipRegion.from_frames(start, end, rate))`
in an `EmitterState` or `Oneshot` literal. The end frame is exclusive.

Immediate replacement keeps the clip ID, cuts its one-shots and fades,
and restarts retained emitters in place.

- `replace_wav_immediate(name, bytes)` decodes once and takes ownership of
  the samples. Invalid WAV returns `.None` and leaves playback unchanged.
- `replace_clip_immediate(name, bytes)` makes the clip unavailable if decoding fails.
- `replace_pcm_immediate(name, samples, channels, rate)` borrows the samples.
  Use `replace_decoded_immediate(name, move pcm)` to transfer an owned
  `DecodedPcm` without copying. Both validate the PCM before changing playback.

Call `stop_all_oneshots()` to cut one-shots and their reverb on the next
`render_frames` call. Retained emitters continue at their current positions.
Audio already queued on an output device is unaffected.

Call `sync_emitter(id, state)` to start or change a retained voice. Set
`playing` to true and supply a clip. For positional sound, supply a position
and positive finite range. Set the listener before `update(dt_secs)` each
game frame. Use `set_spatialization(.Binaural)` for headphones. Enabling it
first prepares the KEMAR filters, so do this outside the render loop.

When rebasing the world, call `move_origin(delta)` once. It subtracts
`delta` from the listener, emitters and spatial one-shots without changing
the mix. A non-finite delta or an overflow cancels the whole shift.
After a successful shift, supply positions in the new coordinates.

## Native (macOS, Linux, Windows)

For native calls, grant the dependency `allow_ffi: true` and provide
[`sgl.audio.Driver`](native.blood). Create an `Output` for the same rate as the offline
engine. Keep it across game frames and call `pump` regularly. At 48 kHz
the 4,096-frame ring holds about 85 ms and a 60 Hz game can pump once per frame.
The callback fills underruns with smooth fade-out silence. Release the owner at shutdown.

- **macOS (`macos.c`):** AudioToolbox (`AudioQueue` + `ExtAudioFile` codec decoding).
- **Linux (`linux.c`):** PulseAudio/PipeWire (`libpulse-simple.so.0` via `dlopen`) with automatic ALSA (`libasound.so.2`) fallback; built-in WAV decoder + optional `libsndfile.so.1` decoding.
- **Windows (`win32.c`):** WASAPI shared-mode stereo float32 (`IAudioClient`) with automatic sample-rate conversion; built-in WAV decoder.

```blood
provide { sgl.audio.Driver } {
    let output = sgl.audio.Output.open(48000)?
    let engine = sgl.audio.AudioEngine.offline(48000)
    // After updating voices each frame
    let _ = output.pump(mut engine)
    output.release()
}
```

## Browser

The application owns the Wasm boundary. Import `createBrowserAudio` from
[web.mjs](web.mjs) and call `host.resume()` from a user gesture.
Use `await host.decode(bytes)` for browser codecs or
`host.loadPcm(samples, channels, rate)` for interleaved floats. Retain the
returned AudioBuffer. To use pure Blood playback instead, the host can
consume the engine's interleaved output directly.

- Call `host.start(buffer, { mix, positional, binaural, cutoff, reverb, bus, pitch, looping, start_phase, region, oneshot })`.
  Pass the engine's spatial mix, cutoff in Hz, a dry-to-room send in
  0–1, and an optional pair of resolved frame indices. A suspended context
  drops one-shots. A rejected start returns null.
- Send live changes with `voice.set(changes)`. Inspect `voice.ended` or
  call `voice.stop()`. Use `host.setPaused(value)` and
  `host.setBusPaused(bus, value)` for transport control. Use
  `host.setMuted(value)` and `host.setBusMuted(bus, value)` to silence
  playback while keeping the clock running.
- Send both channels of `impulse_response(room, host.context.sampleRate)`
  as Float32Arrays to `host.setReverb(wet, left, right)`. Pass just the wet
  level for gain changes. Call `host.close()` at shutdown.

See the [audio contract](../../specs/audio.md) and
[KEMAR attribution](LICENSE-mit-kemar.txt).
