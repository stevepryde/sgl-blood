# sgl.r2d.fs

Add `.Fs` to the application's capabilities and
`Dep { name: "sgl.r2d.fs", caps: [.Fs], allow_ffi: true }` to its dependencies.
The loader uses [`sgl.r2d`](../r2d/README.md) for decoding and encoding.
Its renderer dependency requires FFI permission. Loading files needs only
`std.sys.Fs` at the call site.

- `sgl.r2d.fs.load_texture(path)?` decodes straight RGBA8 pixels.
- `sgl.r2d.fs.load_font(path)?` creates a text renderer.
- `sgl.r2d.fs.save_scene_png(path, width, height, rgba)?` writes tightly packed
  RGBA8 rows after the host completes readback.

For cached textures and Aseprite sheets use `AssetServer.new()` under
`assets` or choose a root directory. Paths are relative to that root.
A sheet uses its sibling PNG. The server caches successful texture loads
in `server.textures`.

```blood
let server = sgl.r2d.fs.AssetServer.with_root("sprites")
let sheet = sgl.r2d.fs.load_aseprite(mut server, "hero.json")?
let background = server.load_texture("background.png")?
```

Run `blood test sgl.r2d.fs` for filesystem cases.
