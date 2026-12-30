// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The inputs of a program that composes no game shader
// (shader_default.wgsl): a zero parameter block and zero instance data, which
// no binding holds, so its pipelines read neither parameter buffer nor the
// instances' shader data. A program composes it or shader_inputs_bound.wgsl,
// exactly one.
static const bool MATERIAL_HAS_SHADER=false;
// The parameters an evaluation at the last submitted frame (`previous`) or
// this frame takes.
ShaderParams material_shader_params(bool previous) {
 return ShaderParams(float4(0.));
}
// The shader data of the instance whose object record is at index `object`,
// at the last submitted frame (`previous`) or this frame.
float4 material_instance(uint object,bool previous) {
 return float4(0.);
}
// The fragment a vertex of scene geometry interpolates (vertex.wgsl,
// material_shader.wgsl's vertex): its world point, normal, UV and colour;
// its unjittered clip positions this frame and the last submitted one as
// x, y and w, all that motion reads (fragment_velocity); its source
// identity, tangent and second UV set, which only
// the pipelines of a material with a map on it read and write
// (material_uv1_enabled), zero in the others.
// A program without a game's shader carries nothing of one, since a tiling
// GPU stores every varying of every vertex it bins (D-180);
// shader_inputs_bound.wgsl's adds what a game's functions pass.
struct Fragment {
 SGL_INVARIANT float4 clip : SV_Position;
 float3 world : TEXCOORD0;
 float3 normal : TEXCOORD1;
 float2 uv : TEXCOORD2;
 float4 color : TEXCOORD3;
 float3 current_clip : TEXCOORD4;
 float3 previous_clip : TEXCOORD5;
 nointerpolation uint2 source_id : TEXCOORD6;
 float4 tangent : TEXCOORD7;
 float2 uv1 : TEXCOORD8;
};
// What the material's vertex function passed its surface function
// (MaterialVertex.custom) and the fragment's instance shader data: zero, as
// the default provider passes and holds.
float4 fragment_custom(Fragment i) {
 return float4(0.);
}
float4 fragment_instance(Fragment i) {
 return float4(0.);
}
float3 fragment_rest_normal(Fragment i) { return i.normal; }
// Sets them on `o`: nothing to carry.
void fragment_set_shader_inputs(inout Fragment o,float4 custom,float4 instance,float3 rest_normal) {
}
