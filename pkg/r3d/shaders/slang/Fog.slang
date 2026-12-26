// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The volumetric fog's froxel volume (stages/fog.wgsl writes it): how its
// depth slices are spaced, where a point at a frame position and view depth
// samples it, and how its in-scattered light and transmittance fog what lies
// behind. Godot b130438's get_depth_at_pos
// (servers/rendering/renderer_rd/shaders/environment/volumetric_fog_process.glsl)
// and volumetric_fog_process and its fog composition
// (shaders/forward_clustered/scene_forward_clustered.glsl), MIT
// (../../LICENSE-godot.txt).

// The frame position of a froxel column's unit x and y, with y down the
// frame, and the view-space point `depth` metres deep along that column's
// ray through `projection`, the unjittered projection's x and y scales and
// x and y offsets as shading::fog::froxel_projection packs them. The one
// column ray: the fog's froxels and the sky's aerial volume
// (stages/sky/aerial_view_lut.wgsl) both take it, so the integration reads
// each column's own air. Their Rust inverse is in
// stages/fog/volume_froxels.rs, which bounds the fog volumes' froxels.
float2 fog_froxel_ndc(float2 unit) {
 return float2(unit.x*2.-1.,1.-unit.y*2.);
}
float3 fog_froxel_view_position(float4 projection,float2 ndc,float depth) {
 return float3((ndc+projection.zw)*depth/projection.xy,-depth);
}
struct FogLayout {
 // One over the fog's length (0 while the fog does not run).
 float inverse_length;
 // How far the aerial slices reach, metres of view depth.
 float aerial_reach;
 uint fog_slices;
 uint aerial_slices;
};
