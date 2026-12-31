# Audio contract

## Clocks and ownership

The application owns the engine, playback clock and optional device.
The [native driver](../pkg/audio/native.blood) reports available stereo frames
in its output ring on macOS, Linux and Windows. The
headless engine retains frame counts and rates. Its `update(dt_secs)`
advances playing voices by elapsed seconds. Offline playback advances only
when `render_frames` writes a caller-owned, even-length interleaved stereo
buffer. Both modes apply the listener pose and reap finished voices during
`update`. Voice and filter preparation happens outside rendering.

Clip names map to stable IDs across replacement and removal. Loading WAV or
PCM with `load_clip` or `load_pcm` crossfades rendered emitters over 5 ms.
Active one-shots keep their old samples until they end.
`replace_clip_immediate`, `replace_wav_immediate`, `replace_pcm_immediate`
and `replace_decoded_immediate` cut all one-shots and outgoing fades for that
ID, restart retained emitters in place with the normal start ramp and release
all superseded banks immediately. Removal stops playback and hides the ID from
lookup until the name is loaded again. Invalid PCM preserves the previous
registration. An undecodable encoded file registers an unavailable clip for
`load_clip`, `replace_clip_immediate` and `load_native`;
`replace_wav_immediate` returns `None` and leaves any previous registration
unchanged.

Raw PCM must have a positive sample rate, at least one whole mono or stereo
frame and finite samples in [-1, 1]. RIFF/WAVE accepts unsigned 8-bit and
signed 16-, 24- and 32-bit little-endian PCM and 32-bit IEEE float.
More than two channels fold to their mean. Regions are half-open durations.
Each endpoint rounds to the nearest decoded frame with ties up. Endpoints
clamp to clip length and an empty region cannot start.

## Voice lifetime

Each emitter ID tracks one state. A non-looping emitter plays once per
start. Toggle playing off and on, change the clip, looping flag or region,
or reload the clip to restart. A start wraps the phase into [0, 1) relative
to its region. Other changes preserve the cursor. At 64 one-shots a new
request replaces the quietest only if its effective gain is strictly higher.

Voice, bus and master volumes multiply. Negative and non-finite levels are
silent. Muting leaves time running. Pausing fades a voice to silence over
5 ms and then holds its cursor. A non-positive or non-finite pitch holds
the cursor silent. Positive pitch clamps to [1/16, 16] and scales the
source-to-output rate ratio. Linear interpolation stays inside the selected
region and wraps at a loop boundary.

## Spatial mix and effects

`move_origin(delta)` subtracts a finite delta from the listener and every
positioned voice, including one-shots. It allocates nothing and preserves
relative offsets, playback, filters and ramps across repeated shifts.
If the delta or any resulting position is non-finite, the entire shift is ignored.

Listener axes are +X right, +Y up and -Z ahead. Finite positive range
uses squared linear distance falloff with exact silence at and beyond the
range. Non-positive or infinite range preserves the stereo pair at full
gain. NaN range is silent. Positional clips fold to mono. Stereo pan uses
cosine and sine gains over a quarter turn. Binaural pan stays centered and
the listener-space direction selects the filters.

The 14 KEMAR elevation rows store 368 directions with 64 samples per ear
at 44.1 kHz. The engine mirrors the measured hemisphere, interpolates
neighboring responses and uses Blackman-windowed sinc resampling. A
Woodworth head radius of 8.75 cm at 343 m/s gives up to 0.66 ms of
fractional delay at the far ear. Direction and mode changes take 5 ms.
The embedded bytes are from SGL's minimum-phase, diffuse-field-equalized
KEMAR set by Bill Gardner and Keith Martin, MIT Media Lab, 1994.
See the [original notice](../pkg/audio/LICENSE-mit-kemar.txt).

Occlusion plus 35% of air absorption times normalized distance controls
a geometric cutoff from 20 kHz to 400 Hz. The second-order Butterworth
filter bypasses fully open. Emitter and one-shot sends share the room
settings and use independent delay lines.
`stop_all_oneshots()` immediately reaps unretained voices,
including outgoing fades, and clears the one-shot tail. Retained emitters
and their room tail continue. Each stereo Freeverb network runs eight
damped combs and four series allpasses per ear, with a 23-sample spread
scaled from 44.1 kHz. The room tail can outlive a voice. Room responses
for convolution run for predelay plus 1.1 times decay, capped at six seconds.

A stereo-linked limiter applies immediate gain reduction at full scale and
releases exponentially over 50 ms. The browser bridge uses the browser's
HRTF panner with gain compensation of 2.063, two convolvers with a 40 ms
transition and a compressor at -0.5 dB, 20:1 ratio, 1 ms attack and 50 ms
release. Its output need not match the offline renderer sample for sample.
