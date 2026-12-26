// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 2 of scene geometry: the material (material.wgsl), the maps every
// binding tier binds and their sampler, and what the scene keeps of it
// beside the values an edit rewrites (MaterialBindings): its binding flags
// (MATERIAL_BINDING_*, map_uv.wgsl), the word of the map bindings past the
// record's sixteen (material_more_map_*), in more_maps, and each map binding's
// transform (map_uv.wgsl), by MATERIAL_SLOT_*. relief_map holds the normal map, else
// the bump map. Rust layout: shading::bind::group2 and
// shading::map_uvs::MaterialBindings.
struct MaterialBindings {
 uint flags;
 uint more_maps;
 MapUv map_uvs[MATERIAL_SLOTS];
};
[[vk::binding(0, 2)]] ConstantBuffer<Material> material;
[[vk::binding(1, 2)]] Texture2D<float4> base_map;
[[vk::binding(2, 2)]] Texture2D<float4> mr_map;
[[vk::binding(3, 2)]] SamplerState tex_sampler;
[[vk::binding(4, 2)]] Texture2D<float4> emission_map;
[[vk::binding(5, 2)]] Texture2D<float4> relief_map;
[[vk::binding(7, 2)]] ConstantBuffer<MaterialBindings> material_bindings;

// Copy fields before passing the record. WGSL disallows uniform pointer parameters.
MapUv raster_map_uv(uint slot) {
 return MapUv(material_bindings.map_uvs[slot].u,material_bindings.map_uvs[slot].v);
}
NormalLayer raster_normal_layer(uint slot) {
 let layer=material.normal_layers[slot];
 return NormalLayer(layer.cycles,layer.scale,layer.strength);
}
