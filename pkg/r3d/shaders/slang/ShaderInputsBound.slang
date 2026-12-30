// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Material parameters and ordinary object data each hold the current and
// last submitted values. Scatter instances carry one static data record.
static const bool MATERIAL_HAS_SHADER=true;
[[vk::binding(20, 2)]] ConstantBuffer<ShaderParams> shader_params;
[[vk::binding(21, 2)]] ConstantBuffer<ShaderParams> previous_shader_params;
ShaderParams material_shader_params(bool previous) {
 if (previous) { return previous_shader_params; }
 return shader_params;
}
#ifndef SGL_SCATTER
[[vk::binding(3, 1)]] StructuredBuffer<float4> object_shader_data;
#endif
float4 material_instance(uint object,bool previous) {
#ifdef SGL_SCATTER
 return scatter_record(object).shader_data;
#else
 return object_shader_data[2u*object+uint(previous)];
#endif
}

// Match the default raster varyings and carry the material's interpolated
// vertex output and flat instance data from the vertex-only storage buffer.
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
 float4 custom : TEXCOORD9;
 nointerpolation float4 instance : TEXCOORD10;
 float3 rest_normal : TEXCOORD11;
};
float4 fragment_custom(Fragment i) { return i.custom; }
float4 fragment_instance(Fragment i) { return i.instance; }
float3 fragment_rest_normal(Fragment i) { return i.rest_normal; }
void fragment_set_shader_inputs(inout Fragment o,float4 custom,float4 instance,float3 rest_normal) {
 o.custom=custom;
 o.instance=instance;
 o.rest_normal=rest_normal;
}
#include "ShaderSceneDepth.slang"
