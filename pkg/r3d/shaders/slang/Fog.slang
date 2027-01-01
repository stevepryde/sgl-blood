// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/sky_model.slang>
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
 return sgl_froxel_ndc(unit);
}
float3 fog_froxel_view_position(float4 projection,float2 ndc,float depth) {
 return sgl_froxel_view_position(projection,ndc,depth);
}
// The view depth at `unit` (0 to 1 across the volume's slices) of a volume
// reaching `length` metres: the slices are spaced by the square, so more of
// them lie near the camera (Godot's default volumetric_fog_detail_spread of
// 2, b130438 scene/resources/environment.h, written as a product and a
// square root where Godot raises to the spread). Its Rust inverse bounds
// the fog volumes' froxels (stages/fog/volume_froxels.rs).
float fog_slice_depth(float unit,float length) {
 return length*unit*unit;
}
// The frame's one fog volume (stages/fog.wgsl integrate writes it): its
// slices, in order, the fog's own (fog_slices, none while the fog does not
// run), at fog_slice_depth over its length; under a procedural sky's aerial
// perspective, aerial_slices more from the fog's length (0 without the fog)
// to aerial_reach of view depth, spaced by the square, each the whole fog
// over the air to its depth; and with them one last slice, the fog alone
// over its whole length, which only the sky takes. Rust mirror:
// shading::fog::FogLayout.
struct FogLayout {
 // One over the fog's length (0 while the fog does not run).
 float inverse_length;
 // How far the aerial slices reach, metres of view depth.
 float aerial_reach;
 uint fog_slices;
 uint aerial_slices;
};
// The volume's slices.
uint fog_volume_slices(FogLayout volume_layout) {
 return volume_layout.fog_slices+select(volume_layout.aerial_slices>0u, volume_layout.aerial_slices+1u, 0u);
}
// The fog's length, metres: 0 while it does not run.
float fog_layout_length(FogLayout volume_layout) {
 return select(volume_layout.fog_slices>0u, 1./volume_layout.inverse_length, 0.);
}
// Where among the volume's slices a point `view_depth` metres deep lies, in
// slices (slice i's centre at i): the fog's slices by fog_slice_depth over
// its length, then the aerial slices, slice k at
// fog length + (reach - fog length) × ((k + 0.5) / aerial_slices)², which
// meet the fog's half a slice past its last; past the last aerial slice it
// stays there. The one mapping from a depth to a slice, which the fog's
// integration inverts (fog_layout_aerial_depth).
float fog_volume_slice(float view_depth,FogLayout volume_layout) {
 let fog=float(volume_layout.fog_slices);
 let length=fog_layout_length(volume_layout);
 if (view_depth<=length) {
  return fog*fog_slice_unit(view_depth,volume_layout.inverse_length)-.5;
 }
 let aerial=float(volume_layout.aerial_slices);
 let beyond=clamp((view_depth-length)/max(volume_layout.aerial_reach-length,1.),0.,1.);
 return min(fog-.5+aerial*sqrt(beyond),fog+aerial-1.);
}
// The view depth aerial slice `slice` of the volume holds (the inverse of
// fog_volume_slice past the fog's length).
float fog_layout_aerial_depth(uint slice,FogLayout volume_layout) {
 let length=fog_layout_length(volume_layout);
 let unit=(float(slice)+.5)/float(volume_layout.aerial_slices);
 return length+(volume_layout.aerial_reach-length)*unit*unit;
}
// Where among a volume's slices (0 to 1 across them) a point `view_depth`
// metres deep lies, the volume reaching one over `inverse_length` metres:
// fog_slice_depth's inverse, and beyond the volume its last slice. Its Rust
// mirror bounds the fog volumes' froxels (stages/fog/volume_froxels.rs).
float fog_slice_unit(float view_depth,float inverse_length) {
 return sqrt(clamp(view_depth*inverse_length,0.,1.));
}
// The froxel volume's coordinate of a point at `uv` on the frame and
// `view_depth` metres deep, a volume reaching one over `inverse_length`
// metres. The fog's injection reprojects its froxels through it.
float3 fog_froxel_coordinate(float2 uv,float view_depth,float inverse_length) {
 return float3(uv,fog_slice_unit(view_depth,inverse_length));
}
// The frame's fog volume's coordinate of a point at `uv` on the frame and
// `view_depth` metres deep. Without aerial slices it is the froxel volume's
// (beyond the fog's length, the sky included, the last slice), as it always
// was; with them, fog_volume_slice's.
float3 fog_volume_coordinate(float2 uv,float view_depth,FogLayout volume_layout) {
 if (volume_layout.aerial_slices==0u) {
  return fog_froxel_coordinate(uv,view_depth,volume_layout.inverse_length);
 }
 return float3(uv,(fog_volume_slice(view_depth,volume_layout)+.5)/float(fog_volume_slices(volume_layout)));
}
// The view depth of the volume's first slice's centre: the fog's first
// slice, else the first aerial slice (7.8 m), and 0 for no volume. A point
// nearer samples that slice, the medium to its depth.
float fog_volume_first_depth(FogLayout volume_layout) {
 if (volume_layout.fog_slices>0u) {
  return fog_slice_depth(.5/float(volume_layout.fog_slices),fog_layout_length(volume_layout));
 }
 if (volume_layout.aerial_slices>0u) {
  return fog_layout_aerial_depth(0u,volume_layout);
 }
 return 0.;
}
// The frame's fog volume `volume` through `volume_sampler` at a point at
// `uv` on the frame and `view_depth` metres deep (fog_volume_coordinate):
// what every draw and source completion fogs a point with. A point nearer
// than the first slice, which holds what lies to its depth, takes its share
// of it, view_depth over the slice's: that share of its in-scatter and its
// transmittance mixed that far from 1, so the fog fades to none at the eye
// and meets the slice at its depth. It is the linear fade the sky's aerial
// volume gives its own first slice (shading/sky.wgsl sample_aerial_volume,
// as Bevy and Wicked Engine fade theirs), which the first aerial slice,
// 7.8 m into that one's 31.25 m, already holds, so without the fog the
// volume shows the air as the aerial volume does at every depth nearer.
float4 fog_volume_sample(Texture3D<float4> volume,SamplerState volume_sampler,float2 uv,float view_depth,FogLayout volume_layout) {
 let sampled=volume.SampleLevel(volume_sampler, fog_volume_coordinate(uv,view_depth,volume_layout), 0.);
 let first_depth=fog_volume_first_depth(volume_layout);
 if (!(view_depth<first_depth)) {
  return sampled;
 }
 let share=max(view_depth,0.)/first_depth;
 return float4(sampled.rgb*share,lerp(1.,sampled.a,share));
}
// The volume coordinate the sky takes: the last slice, which holds the fog
// alone (the sky-view table already holds the air), or, without aerial
// slices, the fog's last.
float3 fog_sky_coordinate(float2 uv,FogLayout volume_layout) {
 if (volume_layout.aerial_slices==0u) {
  return float3(uv,1.);
 }
 let slices=float(fog_volume_slices(volume_layout));
 return float3(uv,(slices-.5)/slices);
}
// Where a planar reflector's reflected view's medium begins (the
// architecture's Frame, "Planar reflections"): at the reflector's `plane`
// (unit normal, d, positive on the reflecting side), which a reflected
// view's fog takes and every other view's holds zero. Its light passes
// through the medium between the plane and what it reflects; the viewer's
// own fog takes the stretch from its eye to the mirror. The one owner of
// that rule, which the fog's injection (whether a froxel holds medium, and
// whether it is wholly out of it) and its integration (where a column's air
// begins) take.
// Whether `plane` bounds the medium: a reflected view's, not zero.
bool fog_has_plane(float4 plane) {
 return any(plane!=float4(0.));
}
// Whether the point `position` lies in the medium: on the plane's
// reflecting side, or anywhere without a plane.
bool fog_in_medium(float3 position,float4 plane) {
 return !fog_has_plane(plane) || dot(plane.xyz,position)+plane.w>=0.;
}
// Whether a froxel lies wholly out of the medium, behind `view_plane`, the
// plane in the view's space: the froxel spans view depths `near` to `far`
// and, across the frame, the column positions `low` to `high` (frame
// position plus the projection's offset, at whose depth d the view point is
// (position × d / `scale`, -d), fog_froxel_view_position). The plane's
// signed distance is linear across the froxel's box, so it is greatest at a
// corner: at depth d, d (across · position - view_plane.z) + view_plane.w,
// where across is view_plane.xy / scale and position the column corner its
// signs pick, and so at near or at far. Out only where that greatest
// distance is negative: a froxel that touches the plane is in.
bool fog_froxel_behind(float4 view_plane,float2 scale,float2 low,float2 high,float near,float far) {
 let across=view_plane.xy/scale;
 let corner=select(across>float2(0.), max(low,high), min(low,high));
 let per_depth=dot(across,corner)-view_plane.z;
 return max(near*per_depth,far*per_depth)+view_plane.w<0.;
}
// How far along the ray from `origin` in the unit `direction` the medium
// begins: 0 without a plane or from an origin on its reflecting side, where
// the ray crosses the plane from behind it, and FOG_NEVER for a ray that
// never reaches it.
float fog_medium_begins(float3 origin,float3 direction,float4 plane) {
 let side=dot(plane.xyz,origin)+plane.w;
 if (!fog_has_plane(plane) || side>=0.) {
  return 0.;
 }
 let toward=dot(plane.xyz,direction);
 if (toward<=0.) {
  return FOG_NEVER;
 }
 return -side/toward;
}
// A distance no ray reaches.
static const float FOG_NEVER=1e30;
// `color` seen through `fog`: the light the fog scatters toward the camera
// (rgb) and its transmittance (a).
float3 fog_composite(float3 color,float4 fog) {
 return fog_composite_premultiplied(color,float3(1.),fog);
}
// fog_composite of `color` premultiplied by a coverage of `alpha`, as a
// blended surface draws it over what lies behind (premultiplied blending):
// the light the fog scatters over the covered share alone, what lies behind
// it already holding its own, as Filament ef1a133 fogs a transparent surface
// (shaders/src/surface_main.fs 84, fogColor.rgb *= fragColor.a; Apache-2.0,
// ../../LICENSE-filament.txt). Filament's fade mode adds its in-scatter whole
// (83-84); a coverage-blended surface takes it over its covered share too,
// which is Porter and Duff's over of the fogged surface, as SGL3D's straight
// alpha blending composed it before. The share is each channel's own: a
// transmissive surface adds light from a frame that already holds its fog,
// by a share that differs between channels (blended_color, geometry.wgsl).
float3 fog_composite_premultiplied(float3 color,float3 alpha,float4 fog) {
 return color*fog.a+fog.rgb*alpha;
}
// A fog volume (content::transient::FogVolume; Rust mirror
// shading::fog::FogVolumeRecord): a box's frame from the world, its half
// size, the density and albedo it adds and its edge fade, and the sphere
// about it.
struct FogVolumeRecord {
 float4x4 local_from_world;
 float3 half_size;
 float density;
 float3 albedo;
 float edge_fade;
 float3 center;
 float radius_squared;
};
