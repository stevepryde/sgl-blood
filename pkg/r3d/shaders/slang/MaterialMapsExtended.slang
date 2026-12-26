// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The material-map provider of the Extended binding tier: samples the maps
// only it binds (bind_material_extended.wgsl) with the view's mip bias
// (neutral 0 for the clearcoat normal map so TAA/FSR negative mip bias does
// not push normal variation past Nyquist). A program composes it or
// material_maps_basic.wgsl, exactly one, and calls it from
// surface_raster.wgsl alone. Each reads its map where its binding samples
// (material_map_uv) at a fragment whose first and second UV sets are `uv`
// and `uv1`.
// The anisotropy map's texel.
float3 material_anisotropy_texel(float2 uv,float2 uv1) {
 return material_map_sample(anisotropy_map,MATERIAL_SLOT_ANISOTROPY,material_map_uv(MATERIAL_SLOT_ANISOTROPY,uv,uv1),view.eye_mip_bias.w).rgb;
}
// The clearcoat, clearcoat roughness, clearcoat normal, iridescence and
// iridescence thickness maps' texels.
float4 material_clearcoat_texel(float2 uv,float2 uv1) {
 return material_map_sample(clearcoat_map,MATERIAL_SLOT_CLEARCOAT,material_map_uv(MATERIAL_SLOT_CLEARCOAT,uv,uv1),view.eye_mip_bias.w);
}
float4 material_coat_roughness_texel(float2 uv,float2 uv1) {
 return material_map_sample(coat_roughness_map,MATERIAL_SLOT_COAT_ROUGHNESS,material_map_uv(MATERIAL_SLOT_COAT_ROUGHNESS,uv,uv1),view.eye_mip_bias.w);
}
float4 material_coat_normal_texel(float2 uv,float2 uv1) {
 return material_map_sample(coat_normal_map,MATERIAL_SLOT_COAT_NORMAL,material_map_uv(MATERIAL_SLOT_COAT_NORMAL,uv,uv1),0.);
}
float4 material_iridescence_texel(float2 uv,float2 uv1) {
 return material_map_sample(iridescence_map,MATERIAL_SLOT_IRIDESCENCE,material_map_uv(MATERIAL_SLOT_IRIDESCENCE,uv,uv1),view.eye_mip_bias.w);
}
float4 material_iridescence_thickness_texel(float2 uv,float2 uv1) {
 return material_map_sample(iridescence_thickness_map,MATERIAL_SLOT_IRIDESCENCE_THICKNESS,material_map_uv(MATERIAL_SLOT_IRIDESCENCE_THICKNESS,uv,uv1),view.eye_mip_bias.w);
}
// The transmission map's texel.
float4 material_transmission_texel(float2 uv,float2 uv1) {
 return material_map_sample(transmission_map,MATERIAL_SLOT_TRANSMISSION,material_map_uv(MATERIAL_SLOT_TRANSMISSION,uv,uv1),view.eye_mip_bias.w);
}
// The thickness map's texel.
float4 material_thickness_texel(float2 uv,float2 uv1) {
 return material_map_sample(thickness_map,MATERIAL_SLOT_THICKNESS,material_map_uv(MATERIAL_SLOT_THICKNESS,uv,uv1),view.eye_mip_bias.w);
}
// The sheen colour and roughness and the diffuse transmission and its
// colour maps' texels.
float4 material_sheen_color_texel(float2 uv,float2 uv1) {
 return material_map_sample(sheen_color_map,MATERIAL_SLOT_SHEEN_COLOR,material_map_uv(MATERIAL_SLOT_SHEEN_COLOR,uv,uv1),view.eye_mip_bias.w);
}
float4 material_sheen_roughness_texel(float2 uv,float2 uv1) {
 return material_map_sample(sheen_roughness_map,MATERIAL_SLOT_SHEEN_ROUGHNESS,material_map_uv(MATERIAL_SLOT_SHEEN_ROUGHNESS,uv,uv1),view.eye_mip_bias.w);
}
float4 material_diffuse_transmission_texel(float2 uv,float2 uv1) {
 return material_map_sample(diffuse_transmission_map,MATERIAL_SLOT_DIFFUSE_TRANSMISSION,material_map_uv(MATERIAL_SLOT_DIFFUSE_TRANSMISSION,uv,uv1),view.eye_mip_bias.w);
}
float4 material_diffuse_transmission_color_texel(float2 uv,float2 uv1) {
 return material_map_sample(diffuse_transmission_color_map,MATERIAL_SLOT_DIFFUSE_TRANSMISSION_COLOR,material_map_uv(MATERIAL_SLOT_DIFFUSE_TRANSMISSION_COLOR,uv,uv1),view.eye_mip_bias.w);
}
