# Layer 3c · Portable scene rays

The portable walker uses the same two buffers on native GPUs and
WebGPU. The source starts with the visibility mask and static and moving
roots. It holds level-zero texture data, material and section records,
indices and packed vertices. The second buffer holds inverse transforms,
model BVHs and both instance BVHs. The model builder uses 16-bin surface
area splits. Each four-way node has outward-rounded bounds and leaves
hold at most four triangles or instance indices. Instance rays preserve
world distance through nonuniform scale.

Set `SceneOptions.ray_data` and `PreparedModelOptions.ray_data` to
`.Disabled` together to omit ray images, ray records and BVHs. Raster
pulling still uses the shared geometry buffer.

Native hosts with compatible adapters can opt into [hardware ray queries](../pkg/r3d/README.md#hardware-ray-queries).
Rigid instances share a BLAS per model. Skinned, morphed and displaced
instances rebuild individual BLASes from their current positions. The
TLAS uses the stable object index as its custom index. Its mask distinguishes
static and moving objects and directional shadow casters. The candidate
query tests masked triangles in the shader. Baseline queries leave masked
rigid models on the portable walk.

- Set `set_ray_visibility_mask` before preparation. Group zero is always
  visible. Opaque and masked rigid meshes participate when capture is
  enabled. A blended mesh needs a ray alpha cutoff. Transmission and
  skinned or morphed instances stay outside the portable walk.
- For a rigid model with ray data and at least four triangles in total,
  call `PreparedModel.with_ray_displacement` before adding it.
  Supply `set_instance_ray_positions` with every model-space vertex in mesh
  order, or call `use_material_ray_displacement` to run each positive-bound
  material vertex shader without external inputs. At least one mesh must
  have such a shader. Other meshes keep their rest vertices in the same BVH.
  Call again after changing the set of displacement shaders. Pass `.None`
  to clear positions. `ray_displacement` reports the selection after
  preparation, including fallback to rest geometry on a storage limit.
- Register a procedural HDR image with `add_ray_emission_shader` and
  attach it to materials with `set_procedural_ray_emission`. Update its
  parameter block with `set_ray_emission_parameters`. External emission requires HDR, so
  `set_ray_emission` rejects the available RGBA8 shader textures.
  Shared images have one mip chain while in use. Pass `.None` to restore
  authored emission before removing a producer.

For GPU displacement or emission, use the caller's command encoder.
Set the clock and consumers before preparing the view. The default
consumers are GI and all reflections.

```blood
let attempt = scene.begin_frame()
scene.set_ray_time(seconds)?
scene.set_ray_consumers(gi,reflections)
scene.prepare_view(camera,size)?
scene.encode_ray_updates(encoder)?
// Record ray consumers and submit the encoder.
let submitted = scene.finish_frame(attempt)
```

Call `discard_frame(attempt)` for an abandoned encoder. A discarded
bake remains dirty for the next attempt. An origin change invalidates a
prepared view and the next prepare rebases both instance trees.
