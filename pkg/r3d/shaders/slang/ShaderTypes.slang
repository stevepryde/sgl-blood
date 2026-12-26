// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The shader contract (the package README's "Programmable surfaces";
// specs/sgl3d-architecture.md, Shader contract): what a game's WGSL module
// (Scene::add_shader) receives and returns. A game's module defines
// `struct ShaderParams`, `material_vertex` and `material_surface` over these
// structs, and from material_surface may call the scene depth functions its
// program's provider declares (shader_scene_depth_none.wgsl,
// shader_scene_depth.wgsl): scene_depth_available, scene_depth,
// scene_depth_behind and scene_volume_path, which return SCENE_DEPTH_FAR at
// the sky (view_depth.wgsl, with projected_view_depth, the view depth of a
// device depth under a projection). sgl_filter_roughness(roughness,
// normal_variance) filters perceptual roughness (shader_filter.wgsl).
// Nothing else SGL3D declares is the
// contract. SGL3D's own programs compose shader_default.wgsl in its
// place, whose functions return their argument.
// The pattern is Filament ef1a133's materialVertex() and material()
// (shaders/src/surface_main.vs, surface_main.fs,
// surface_material_inputs.vs and .fs) and Godot b130438's vertex() and
// fragment() (scene_forward_clustered.glsl), which every pass of a material
// compiles.

// A vertex in and out of material_vertex, in the mesh's own units and axes,
// after SGL3D's skinning and morphing and before the instance's pose:
// `normal` unit, at rest, after morphing and after skinning (morphs that
// cancel it leave the rest normal), and `tangent` xyz a unit vector in the
// normal's plane, w its handedness (+1 or -1), at rest and after skinning,
// while morph targets add their tangent deltas without renormalising or
// re-orthogonalising (as Bevy's morph_vertex, which the deform stage
// ports), so a morphed vertex's frame is only approximately orthonormal;
// morphs that cancel a tangent, or a skin that collapses it, leave its xyz
// zero with its handedness, which a shader that normalises the tangent
// guards. A normal material_vertex returns is made unit, and a zero one
// keeps the normal it was given. A vertex without an authored
// tangent (none, along the normal, or handedness not +1 or -1) gets an
// arbitrary one in the normal's plane, handedness +1, never zero, which a
// shader cannot tell from an authored one: a shader used on meshes without
// authored tangents derives its frame itself, as from screen derivatives
// in material_surface (as SGL3D's own normal maps do on a material such a
// mesh draws), or has such meshes
// flagged through its ShaderParams or shader data; `color` linear RGB and
// alpha, as asset::Vertex::color;
// `shader_data` the mesh's per-vertex data (PreparedModel::with_shader_data),
// zero without any; `custom` what the shader passes to material_surface,
// interpolated, zero in.
struct MaterialVertex {
 float3 position;
 float3 normal;
 float4 tangent;
 float2 uv;
 float4 color;
 float4 shader_data;
 float4 custom;
};
// What material_vertex evaluates at: the instance's pose `model`, its
// shader data `instance` (Scene::set_instance_shader_data), the frame's
// `time` (FrameInput::elapsed_seconds in f32, which loses precision over a
// long session) and `phase` (where that time falls in the hour over which
// material animation repeats exactly, 0..1), and whether this is the
// evaluation at the last submitted frame (`previous`), whose time, phase,
// parameters, pose and instance data it then holds, from which motion is
// measured.
struct VertexContext {
 float4x4 model;
 float4 instance;
 float time;
 float phase;
 bool previous;
};
// A surface in and out of material_surface: the material's record and maps
// already evaluated at the fragment. `base_color` is linear RGB, the
// record's base times its base map and the vertex colour, its alpha the
// fragment's coverage; `roughness` perceptual; `normal` unit, in the render
// frame's world space on the shaded side, the mapped normal; `occlusion` the
// material's visibility, 1 for none, which occludes ambient light and
// micro-shadows direct light (D-66); `specular`
// KHR_materials_specular's strength; `transmission` KHR_materials_
// transmission's share; `thickness` KHR_materials_volume's, in the mesh's
// units; `attenuation` the Beer-Lambert coefficient per metre, finite and
// nonnegative; `ior` at least 1, 0 for an infinite one.
struct MaterialSurface {
 float4 base_color;
 float3 emission;
 float metallic;
 float roughness;
 float3 normal;
 float occlusion;
 float specular;
 float clearcoat;
 float coat_roughness;
 float transmission;
 float thickness;
 float3 attenuation;
 float ior;
 float dispersion;
};
// What material_surface evaluates at: the fragment's render-frame
// `position` (displaced), its interpolated `geometry_normal` on the shaded
// side, the unit direction toward the viewer `view` (toward the eye under a
// perspective projection, the camera's backward axis under an orthographic
// one), its `uv` and `color`, material_vertex's `custom`, the instance's
// data, pose and the pose's axis scales `model_scale`, the frame's `time`
// and `phase`, whether it is the material's authored
// `front`, its `pixel` in the pass's target in texels, its linear
// `view_depth` in metres, its mip-biased world derivatives, and the view's
// first active directional light (`sun_dir`, unit world-space direction
// toward the light, and `sun_color`, linear RGB normal-incidence
// illuminance, both zero when no active directional light reaches the view).
struct SurfaceContext {
 float3 position;
 float3 geometry_normal;
 float3 view;
 float2 uv;
 float4 color;
 float4 custom;
 float4 instance;
 float4x4 model;
 float3 model_scale;
 float time;
 float phase;
 bool front;
 float2 pixel;
 float view_depth;
 // Mip-biased world derivatives, evaluated before divergent game code.
 float3 position_dx;
 float3 position_dy;
 float world_pixel_size;
 // The view's first active directional light; both zero when none is active.
 float3 sun_dir;
 float3 sun_color;
};
