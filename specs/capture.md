# Offline capture contract

`sgl.capture` accepts opaque, tightly packed RGBA8 in display order.
Width and height must be even and at least two. The frame rate is an
integer from 1 through 1000. The output path must be nonempty.
`expected_frame_bytes()` validates these fields and returns width × height
× 4, rejecting overflow beyond u64. Each accepted frame advances the
presentation time by 1/fps seconds.

## Encoding

Native opens probe the chosen program with `-version`, create missing
output directories and stream raw frames to stdin. A missing or unsuccessful
probe returns `EncoderNotFound`. Other launch I/O failures return `Io`.
On Wasm a valid open returns `EncoderNotFound` before any host I/O.

Output uses libx264 and MP4 fast start. Alpha is discarded. Lossless
applies to the encoded YUV samples after RGB conversion.

| Quality | Pixel format | Preset | CRF |
| --- | --- | --- | --- |
| Low | yuv420p | veryfast | 28 |
| Standard (default) | yuv420p | fast | 20 |
| High | yuv420p | medium | 14 |
| Lossless | yuv444p | ultrafast | 0 |

The default is silent. Optional WAV input must resolve to a regular file
distinct from the output, including through symbolic and hard links.
For `open_with_audio`, invalid paths fail with `InvalidConfig` before the probe. Relative paths
starting with a dash or containing a colon before the first slash or
backslash get a literal `./` prefix when passed to FFmpeg.

Audio starts at frame zero. FFmpeg pads short WAVs with silence and
trims long WAVs to the video duration. Keep audio through the end of
the last video frame, including any AAC packet that straddles the video
end. Audio may extend past the video by less than one AAC packet.
Invalid or truncated PCM can fail during writing or finish.

For a WAV produced during capture, open a silent writer and consume it with
`finish_with_audio`. It validates the WAV before closing the encoder and
again after video completion. Invalid input or an already audio-enabled
writer aborts the encoder and returns `InvalidConfig`.

The same program muxes the finished H.264 stream with AAC using `-c:v copy`
and pads the audio with silence. The output duration is the recorded frame
count divided by the frame rate, rounded up to the next microsecond. No raw
frame spool or second video encode is needed.

## Ownership and errors

Consume every linear writer with `finish`, `finish_with_audio` or `abort`.
All three require `std.sys.Fs` and `std.sys.Process`. From open onward the
encoder writes to a private sibling file. Deferred muxing uses a second
sibling for the combined MP4. Only successful finish publishes the final
MP4 by atomic rename. Abort and failed finish clean up temporary files
and preserve any existing destination, even when it aliases a deferred WAV.

A size mismatch reports expected and actual byte counts and leaves the
writer usable.
Only complete writes increment the count. A pipe failure closes stdin,
drains diagnostics and reaps the encoder. Further correctly sized writes
and finish then return `EncodeFailed`.

Finish sends EOF and waits. Zero frames or an unsuccessful exit returns
`EncodeFailed`, preferring trimmed stderr (or the underlying error with
exit status when stderr is empty). On POSIX targets, at most 65,536
diagnostic bytes are retained with a truncation marker for excess; on
Windows, Blood 0.0.22's `IoChild.write_some` buffers captured stderr
internally before returning (tracked for upstream improvement). Success
returns the frame count.

While streaming, an idle timeout applies only when stdin is blocked and
stderr has produced diagnostics or closed. After stdin closes, the timeout
applies only to audio encoding with `-xerror` after an error diagnostic.
A stall kills and reaps the process group and returns `EncodeFailed`.
Normal recording and silent encoder flushes have no time limit. Abort
kills and reaps the active process group without waiting for a valid MP4.
