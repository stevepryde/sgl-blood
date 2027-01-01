# Standalone display smoke test

The headless host renders an HDR sun and a diagonal edge. It reads back the
scene, the linear AgX Punchy output with bloom, and the SMAA output. The
checks compare the halo to a matching dark background and count pixels
blended across the diagonal. No scene renderer is required.

From the repository root, regenerate the embedded scene after editing the
Slang source or its includes, then build and run the example.

```sh
(cd tools/shader_tool && blood build shaders.main -o ../../out/sgl-shaders)
out/sgl-shaders compile examples/display_smoke/scene.slang --namespace display_smoke --name SCENE -o examples/display_smoke/scene_generated.blood
BLOOD_CC="$PWD/scripts/sgl-cc" blood build display_smoke.main --release -o out/display_smoke
out/display_smoke
```
