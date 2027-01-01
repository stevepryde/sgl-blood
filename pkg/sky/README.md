# sgl.sky

Atmospheric scattering, sky backgrounds and probe filtering for a caller-owned GPU and command encoder.

Share a `SkyPool` between cameras on one device. Prepare the atmosphere before using its slot for `AerialSkyPass` or `SkyBackdropPass`. A solid backdrop or panorama needs no pool. Use `ProbePrefilterPass` for captured cubemaps.

The scattering model draws on [Bruneton](LICENSE-bruneton.txt) and [Bevy](LICENSE-bevy.txt). The atlas follows [Three.js](LICENSE-three.txt) CubeUV. Cubemap roughness follows [Filament](LICENSE-filament.txt). See also the [Wicked Engine license](LICENSE-wicked.txt).

Declare `Dep { name: "sgl.sky", allow_ffi: true }` and provide `sgl.gpu.Driver`. WebGPU applications load `sky.shaders.gz`. Native builds use the [shader pack](../../docs/getting-started.md#building-a-game).

See the [API contract](../../specs/sky.md) and [headless example](../../examples/layer2_smoke/main.blood).
