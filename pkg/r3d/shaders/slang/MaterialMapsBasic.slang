// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The material-map provider of the Basic binding tier, which binds none of
// the Extended tier's maps: each reads white, the texel an absent map reads.
// Their bits are clear on Basic, and a map whose white texel is not its
// neutral is read only with its bit. A program composes it or
// material_maps_extended.wgsl, exactly one.
float3 material_anisotropy_texel(float2 uv,float2 uv1) {
 return float3(1.);
}
float4 material_clearcoat_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_coat_roughness_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_coat_normal_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_iridescence_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_iridescence_thickness_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
// The transmission map's texel.
float4 material_transmission_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
// The thickness map's texel.
float4 material_thickness_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_sheen_color_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_sheen_roughness_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_diffuse_transmission_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
float4 material_diffuse_transmission_color_texel(float2 uv,float2 uv1) {
 return float4(1.);
}
