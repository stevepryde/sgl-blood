// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The material's shader functions (shader_contract.wgsl) where SGL3D calls
// them. Its vertex function: in every pass that rasterises scene geometry,
// after SGL3D's
// deformation and before the instance's pose, as Filament ef1a133 calls
// materialVertex() after morphing and skinning (shaders/src/surface_main.vs)
// and Godot b130438 its vertex() over its already skinned vertices
// (scene_forward_clustered.glsl). The camera's passes that write motion
// evaluate it again at the last submitted frame (motion_vertices), with that
// frame's time, phase, parameters, pose and instance data, as Godot's
// motion-vector variant calls vertex_shader() twice
// (scene_forward_clustered.glsl 776–860). Its surface function: where
// surface_raster.wgsl's raster_material and a masked caster's coverage
// evaluate the material, at the context material_context gives it. Reads
// `view`, `frame`, `objects` and its program's inputs (material_instance,
// material_shader_params).

// Whether the pipeline writes motion, so its vertices are evaluated at the
// last submitted frame too: a pipeline constant (view::pipelines), off for
// the blended draws and the temporal composition mask, which write none. It
// changes no input of the evaluation this frame.
[[vk::constant_id(111)]] const bool motion_vertices = true;
// What material_vertex evaluates the instance whose object record is at
// index `object` at: this frame, or the last submitted one (`previous`).
VertexContext material_vertex_context(uint object,bool previous) {
 if (previous) {
  return VertexContext(raster_object(object).previous_model,material_instance(object,true),frame.previous_elapsed_seconds,frame.previous_animation_phase,true);
 }
 return VertexContext(raster_object(object).model,material_instance(object,false),frame.elapsed_seconds,frame.animation_phase,false);
}
// `rest` as the material's vertex function places it for the instance at
// `object`, this frame or the last submitted one (`previous`): a normal the
// function changed is made unit again, and one it made zero, which has no
// direction and which the contract does not allow, keeps the rest normal
// rather than becoming NaN; the pose's transforms (object_normal,
// object_tangent) make the tangent perpendicular to it.
MaterialVertex material_shaded_vertex(uint object,MaterialVertex rest,bool previous) {
 var shaded=material_vertex(rest,material_vertex_context(object,previous),material_shader_params(previous));
 if (any(shaded.normal!=rest.normal)) {
  let length2=dot(shaded.normal,shaded.normal);
  shaded.normal=select(length2>0., shaded.normal*rsqrt(length2), rest.normal);
 }
 return shaded;
}
// The fragment of vertex `rest` of the instance whose object record is at
// index `object`, with its second UV set. Motion is
// measured from `previous_position` at the instance's previous pose, where
// the pipeline writes motion as the material's vertex function places it
// at the last submitted frame, with this frame's normal and tangent.
Fragment vertex(uint object,MaterialVertex rest,float2 uv1,float3 previous_position) {
 Fragment o = {};
 let model=raster_object(object).model;
 let v=material_shaded_vertex(object,rest,false);
 let p=object_world_point(object,v.position);
 o.clip=scene_raster_clip(p);
 o.world=p.xyz;
 let mirrored=object_mirrored(object);
 o.normal=object_normal(model,v.normal,mirrored);
 o.tangent=object_tangent(model,v.tangent,normalize(o.normal),mirrored);
 o.uv=v.uv;
 o.uv1=uv1;
 o.color=v.color;
 fragment_set_shader_inputs(o,v.custom,material_instance(object,false),object_normal(model,rest.normal,mirrored));
 let current=mul(p,view.stable_view_projection);
 o.current_clip=current.xyw;
 var previous=rest;
 previous.position=previous_position;
 if (motion_vertices) {
  previous=material_shaded_vertex(object,previous,true);
 }
 o.previous_clip=(mul(mul(float4(raster_placed(object,previous.position,true),1),raster_object(object).previous_model),view.previous_view_projection)).xyw;
 return o;
}
// The unit view vector of the pass's view at `world` (pbr_view): toward its
// eye under a perspective projection, its backward axis, its view matrix's
// third row, under an orthographic one.
float3 material_view(float3 world) {
 let backward=float3(view.view[0].z,view.view[1].z,view.view[2].z);
 return pbr_view(world,view.eye_mip_bias.xyz,backward,projection_perspective(view.projection));
}
// A fragment's position's screen derivatives under the view's mip bias, as
// material samples follow their UVs': the footprint along which decals and
// spot cookies select the decal atlas's level.
float3 raster_position_dx(float3 world) {
 return ddx(world)*exp2(view.eye_mip_bias.w);
}
float3 raster_position_dy(float3 world) {
 return ddy(world)*exp2(view.eye_mip_bias.w);
}
// What the material's surface function evaluates a fragment of the instance
// whose object record is at index `object` at (shader_contract.wgsl's
// SurfaceContext): its render-frame position `world`, geometry normal on
// the shaded side, UV, colour and `custom`, its instance's shader data
// `instance`, which its vertex passed it (material_instance), whether it is
// the material's authored front, and its `pixel` in the pass's target. A
// shadow view's eye and depth are its light's view's.
SurfaceContext material_context(uint object,float3 world,float3 geometry_normal,float2 uv,float4 color,float4 custom,float4 instance,bool front,float2 pixel) {
 let model=raster_object(object).model;
 let view_depth=-(mul(float4(world,1.),view.view)).z;
 let dx=raster_position_dx(world);
 let dy=raster_position_dy(world);
 return SurfaceContext(world,geometry_normal,material_view(world),uv,color,custom,instance,model,transmission_model_scale(model),frame.elapsed_seconds,frame.animation_phase,front,pixel,view_depth,dx,dy,max(length(dx),length(dy)),frame.primary_sun.sun_dir,frame.primary_sun.sun_color);
}
