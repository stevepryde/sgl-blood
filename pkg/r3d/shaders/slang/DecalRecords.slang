// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A decal's record, at its identity's index in group 0's `decals` (Scene::
// add_decal). Rust mirror: shading/decals.rs; the layout test compares the
// two.
struct Decal {
 // From the world to the box's decal space, Godot b130438's DecalData.xform:
 // x and z across its images from 0 to 1 (the images' U and V), y from -1
 // at its lower face to 1 at its upper.
 float4x4 decal_from_world;
 // The box's unit axes in the world: its normal map's tangent frame
 // (Godot's normal_xform), y also the direction its normal fade measures
 // from (Godot's normal); and its fades.
 float3 x_axis;
 float upper_fade;
 float3 y_axis;
 float lower_fade;
 float3 z_axis;
 float normal_fade;
 // Linear RGB and alpha that multiply its base colour image.
 float4 color;
 // Where each of its images is in the decal atlas: offset in xy and size in
 // zw, in atlas UV; all zero for a map it does not have.
 float4 base_color_rect;
 float4 normal_rect;
 float4 metallic_roughness_rect;
 float base_color_mix;
 float padding[3];
};
