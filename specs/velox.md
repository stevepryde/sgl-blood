# Velox contract

The [game](../examples/velox_native/main.blood) creates the device, queue, textures,
encoder and single-sample output view. The caller submits once after each
encoded frame and owns presentation, readback and query resolution. The
renderer never waits for the GPU. An overlay may load the same target.

The [Velox package](../pkg/velox/) owns shader specialization, explicit
layouts, resource lifetimes, culling and pass order. [sgl.gpu](../pkg/gpu/)
maps GPU operations to Metal, Vulkan, Direct3D 12 and browser WebGPU. Host
handles are borrowed, device-specific and valid for their declared lifetimes.

1. Accept empty scenes, indexed textured geometry, instanced tints and
   placements, up to 64 point lights and 1,024 emitters, a sun, optional
   spot and water, and an optional generated `Style`. Compile the default
   and game [Slang callbacks](../pkg/velox/shaders/slang/style.slang) with
   the [shared style compiler](../tools/shader_tool/velox.blood). Check each function,
   including unused helpers, against a 256-iteration budget with nested
   calls. Reject extra bindings, entry points and resource reads outside
   the calling pass. Report style errors during generation.
2. Snap four cascades, update changed shadow and flux maps, gather live
   irradiance, render reflections, draw the main view at native resolution
   with four samples, resolve water and sprites, then apply AO, atmosphere,
   bloom, exposure and display mapping. Do not retain previous frame color
   or depth. Encode display values once on RGBA/BGRA UNORM or sRGB views.
3. Bound displacement on all axes under nonuniform scale. Preserve tangent
   handedness under reflection. Changes to caster placements invalidate
   cached maps. Resize replaces all size-dependent views and groups.
4. Reuse CPU scratch, GPU buffers, views, pipelines and groups after warmup
   at fixed dimensions and capacity. Timestamp writes are optional.
5. Keep the same implementation on native and WebGPU. Test visibility,
   reflections and resize against geometry and real GPU pixels. Keep scene
   names, camera paths, asset loading and capture policy in consumers.
