// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// An instance's material override (Scene::set_instance_material_override;
// the architecture's Scene records): what
// its object record holds of it, for every reader of a material's base
// colour, coverage and emission, raster and ray alike, so the camera, the
// casters and the rays draw one instance one way. A record without the
// override bit reads as no override whatever its fields hold, so a zeroed
// record is a plain instance's. Reads the object records.
// The factor of the base colour and alpha of every mesh instance `object`
// draws: one without an override.
float4 object_override_tint(uint object) {
 return select((raster_object(object).flags&OBJECT_HAS_OVERRIDE)!=0u, raster_object(object).override_tint, float4(1.));
}
// The light added to what every mesh instance `object` draws emits: none
// without an override.
float3 object_override_emission(uint object) {
 return select((raster_object(object).flags&OBJECT_HAS_OVERRIDE)!=0u, raster_object(object).override_emission, float3(0.));
}
// Whether instance `object`'s override fades it: its meshes whose material
// is opaque are drawn blended, by their alpha (material_blends).
bool object_override_blends(uint object) {
 return (raster_object(object).flags&OBJECT_OVERRIDE_BLENDED)!=0u;
}
