// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A rasterized texel's base colour, where its first and second UV sets are
// `uv` and `uv1`: the material's base times the vertex colour and the base
// map at its binding's coordinates (material_map_uv), sampled with the
// view's mip bias. Every raster pass that reads it, lit and caster alike,
// takes it from here.
float4 material_base_color(float2 uv,float2 uv1,float4 color) {
 return material.base*color*material_map_sample(base_map,MATERIAL_SLOT_BASE,material_map_uv(MATERIAL_SLOT_BASE,uv,uv1),view.eye_mip_bias.w);
}
// A rasterized texel's material maps, white where a view samples none: its
// base colour (material_base_color), its emission map's colour and its
// metallic-roughness, occlusion (material_occlusion's: the
// metallic-roughness texel but for an occlusion map of its own), specular,
// clearcoat, clearcoat roughness, transmission and thickness maps' texels.
struct MaterialTexels {
 float4 base_color;
 float3 emission;
 float4 metallic_roughness;
 float4 occlusion;
 float4 specular;
 float4 coat;
 float4 coat_roughness;
 float4 transmission;
 float4 thickness;
};
// The material's surface (shader_contract.wgsl's MaterialSurface) at
// texels `t` with the mapped normal `normal`: each value its record's
// factor times its map's channel (material.wgsl), as a material's shader
// function receives it.
MaterialSurface material_texel_surface(MaterialTexels t,float3 normal) {
 let mr=t.metallic_roughness;
 return MaterialSurface(t.base_color,material.emission*t.emission,material.metallic*mr.b,material.roughness*mr.g,normal,material_occlusion(material,t.occlusion),material_specular(material,t.specular),material_coat(material,t.coat),material_coat_roughness(material,t.coat_roughness),material_transmission(material,t.transmission),material_thickness(material,t.thickness),material.attenuation,material.ior,material.dispersion);
}
// Whether the pipeline draws a masked material, whose fragments discard the
// texels it cuts out: a pipeline constant (view::pipelines::Alpha), so
// pipelines of opaque materials have no discard and keep early depth.
[[vk::constant_id(109)]] const bool alpha_mask = false;

// Discards a fragment of base alpha `alpha` that the masked material cuts
// out (material_cut_out). Called after a fragment's last derivative.
void material_alpha_discard(float alpha) {
 if (alpha_mask && material_cut_out(material,alpha)) {
  discard;
 }
}
