# sgl.r3d on WebGPU

From the repository root, use the [web build prerequisites](../../docs/examples.md) and run

```sh
scripts/build web
python3 -m http.server --bind 127.0.0.1 8000
```

Open [the example](http://127.0.0.1:8000/examples/r3d_web/) in a WebGPU browser.
Serve the repository root so the page can load the GPU bridge,
`out/r3d_web.wasm` and the R3D, Fidelity and Post FX shader packs produced
by the same build. See [prebuilt archives](../../docs/getting-started.md#shader-packs-for-pinned-games)
for SDK-free builds.

[Blood](demo.blood) keeps a scene, renderer and view alive for three submissions.
The [browser host](web.mjs) requests a default WebGPU device, runs
`Renderer.compile` on a disposable encoder and waits for pipeline creation.
It checks GPU error scopes before committing each frame and releases the
owners even if planning fails.

The host maps one reusable buffer containing the sRGB image and reversed
depth. It checks both sides of the image for the lit red diamond and blue
background, moves the instance to the right, then restores its original
position and compares the warmed frame with the first. The two canvases
show the two positions.
Wait for `document.documentElement.dataset.result` to become `pass` or
`fail`. On failure, the page displays the error in `output`.

After `scripts/build web`, run both this example and Velox in headless Google
Chrome with `uv run scripts/test-web.py`. The test starts its own loopback
server and uses the installed browser. On Linux runners without a GPU, use
`uv run scripts/test-web.py --swiftshader` for software rendering.
