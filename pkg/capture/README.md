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
frame zero. Keep the WAV readable through finish. FFmpeg overwrites an
existing output. Aborting can leave an incomplete file.

The configuration, quality tiers and errors are portable to Wasm. Encoding
requires a native host. See the [capture contract](../../specs/capture.md).
