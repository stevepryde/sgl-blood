// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Scene geometry's vertex stage: the drawn instance's transform of
// positions, normals and tangents by its object record
// (material_shader.wgsl places the vertex). Reads `view` and `objects`. The
// fragment a vertex interpolates (`Fragment`) is declared by the program's
// shader inputs, shader_inputs_none.wgsl or shader_inputs_bound.wgsl, since
// only a program that composes a game's shader carries what its functions
// pass (D-180).
// Keep projection separate from the view transform. Precomposing P*V lets
// translation cancellation corrupt tiny depth gaps before rasterization.
// Upchurch & Desbrun, Tightening the Precision of Perspective Rendering (2012).
float4 scene_clip_position(float4 world,float4x4 view,float4x4 projection) {
 let view_position=mul(world,view);
 return mul(view_position,projection);
}
// Whether the pose of the instance whose object record is at index `object`
// mirrors: its record's OBJECT_MIRRORED, which the CPU sets where the
// pose's determinant is negative, as it chooses the instance's pipeline
// variant's cull, so no stage takes the determinant itself.
bool object_mirrored(uint object) {
 return (raster_object(object).flags&OBJECT_MIRRORED)!=0u;
}
// Cofactor(model) is inverse-transpose(model) times its determinant. Only
// normal direction survives interpolation; remove the determinant sign here
// (`mirrored`, object_mirrored).
float3 object_normal(float4x4 model,float3 normal,bool mirrored) {
 return cofactor_normal(model,normal)*select(mirrored, -1., 1.);
}
// The tangent `t` under `model`, in the plane of `normal`, the unit world
// normal object_normal gave its vertex, so a vertex takes the cofactor once.
float4 object_tangent(float4x4 model,float4 t,float3 normal,bool mirrored) {
 let n=normal;
 let transformed=(mul(float4(t.xyz,0.),model)).xyz;
 let projected=transformed-n*dot(n,transformed);
 let handed=t.w*select(mirrored, -1., 1.);
 if (dot(projected,projected)==0.) {
  return float4(0.,0.,0.,handed);
 }
 return float4(normalize(projected),handed);
}
// The rotation-independent scale of `model` on each axis, which takes a
// volume's thickness, given in the mesh's units (KHR_materials_volume), into
// the world's: the one owner of that scale, which every volume lobe takes,
// the refracted one along its ray (transmission.wgsl) and the diffusely
// transmitted one as one length (transmission_world_thickness).
float3 transmission_model_scale(float4x4 model) {
 return float3(length(model[0].xyz),length(model[1].xyz),length(model[2].xyz));
}
// A volume's thickness `thickness`, in the mesh's units, as one world length
// for an instance posed by `model`: times the mean of its axis scales
// (transmission_model_scale), as the Khronos glTF Sample Renderer 0686eb2
// scales it for diffuse transmission (source/Renderer/shaders/pbr.frag
// 174–177).
float transmission_world_thickness(float thickness,float4x4 model) {
 let scale=transmission_model_scale(model);
 return thickness*(scale.x+scale.y+scale.z)/3.;
}
// Raster winding reverses under mirrored poses; material sides stay
// authored: whether a face raster takes as `front` of the instance whose
// object record is at index `object` is its material's front.
bool object_front(uint object,bool front) {
 return front!=object_mirrored(object);
}
// The interpolated vertex normal `normal`, unit, on the side shaded: the
// material's `front`, or its back.
float3 side_normal(float3 normal,bool front) {
 return normalize(normal)*select(front, 1.0, -1.0);
}
// The world-space point of `position` on the instance whose object record is
// at index `object`. Both `vertex` and `depth_vs` place their `@invariant`
// raster clip position through this and `scene_raster_clip`.
float4 object_world_point(uint object,float3 position) {
 return mul(float4(raster_placed(object,position,false),1.),raster_object(object).model);
}
// Where raster draws the world point `world`: its clip position, which
// the view's jitter offsets in xy by 2 * jitter * w. The transmitted light's
// exit point projects through it too (transmission.wgsl).
float4 scene_raster_clip(float4 world) {
 let clip=scene_clip_position(world,view.view,view.projection);
 return float4(clip.xy+2.*view.jitter*clip.w,clip.zw);
}

static const uint OBJECT_HAS_OVERRIDE=16u;
static const uint OBJECT_OVERRIDE_BLENDED=32u;
static const uint OBJECT_MIRRORED=64u;
static const uint OBJECT_PREVIOUS_MIRRORED=256u;
