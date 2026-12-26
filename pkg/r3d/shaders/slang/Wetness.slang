// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Lagarde, Water drop 3b (2013), explicit porosity. Use the wet
// dielectric share for the film and the porous share for absorption.
// Smooth before filtering to preserve subpixel normal variance.
[[vk::constant_id(130)]] const bool MATERIAL_WET = false;
MaterialSurface material_wetness(MaterialSurface base) {
 if (!MATERIAL_WET) { return base; }
 let film=modifiers.wetness*(1.-base.metallic);
 if (film<=0.) {
  return base;
 }
 var wet=base;
 wet.base_color=float4(base.base_color.rgb*(1.-.7*modifiers.porosity*film),base.base_color.a);
 wet.roughness=lerp(base.roughness,min(base.roughness,PBR_MIN_PERCEPTUAL_ROUGHNESS),film);
 // Zero encodes infinite IOR. Interpolate its reciprocal in that case.
 wet.ior=lerp(base.ior,1.333,film);
 if (base.ior==0.) {
  wet.ior=1.333/film;
 }
 return wet;
}
