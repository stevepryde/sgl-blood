# sgl.capture

Stream tightly packed RGBA8 frames to a native FFmpeg process. The caller
owns rendering, readback and timing. The output plays at the configured
frame rate regardless of how long each frame takes to render.

Add `Dep { name: "sgl.capture", caps: [.Fs, .Process] }` to the consuming
workspace package and allow both capabilities. Install FFmpeg with libx264
on PATH. The native tests also use ffprobe and a POSIX shell.

```blood
fn save(frames: Vec<Vec<u8>>) -> u64
    needs { std.sys.Fs, std.sys.Process } fails { sgl.capture.VideoError } {
    let config = sgl.capture.VideoConfig.new(1920, 1080, 60, "out/clip.mp4")
    let writer = sgl.capture.VideoWriter.open(config)?
    for frame in frames {
        try { writer.write_frame(frame)? } catch {
            e => { sgl.capture.VideoWriter.abort(move writer); fail e },
        }
    }
    sgl.capture.VideoWriter.finish(move writer)?
}
```

Use `VideoWriter.open_with_audio(config, wav_path)` for AAC audio from
frame zero. Keep the WAV readable through finish.

If the WAV is being recorded alongside the video, open with
`VideoWriter.open(config)`, stream frames as usual, close the WAV, then
call `VideoWriter.finish_with_audio(move writer, wav_path)?`. Use a separate
WAV file from the start. The writer streams directly to H.264, then copies
that video into the final MP4 with padded or trimmed AAC audio. Corrupt
audio returns `EncodeFailed` even if FFmpeg stalls while shutting down.

## Ownership

Consume every writer with `finish`, `finish_with_audio` or `abort`, including
after a write error. All three need `std.sys.Fs` and `std.sys.Process`.
Encoding uses private files beside the destination. A successful finish
atomically replaces the destination. Abort or failed finish removes the
temporary files and leaves any previous output intact.

The configuration, quality tiers and errors are portable to Wasm. Encoding
requires a native host. See the [capture contract](../../specs/capture.md).
