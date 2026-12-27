// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Filament's desktop MIN_PERCEPTUAL_ROUGHNESS and normalFiltering
// (ef1a133, Apache-2.0, ../../LICENSE-filament.txt). Add variance to GGX
// alpha squared. Displacement and raster must use the same vertex filter.
static const float PBR_MIN_PERCEPTUAL_ROUGHNESS=.045;
float pbr_filtered_roughness(float rough,float kernel_roughness) {
 let perceptual=clamp(rough,PBR_MIN_PERCEPTUAL_ROUGHNESS,1.);
 let roughness=perceptual*perceptual;
 let square_roughness=saturate(roughness*roughness+kernel_roughness);
 return sqrt(sqrt(square_roughness));
}
float sgl_filter_roughness(float roughness,float normal_variance) {
 return pbr_filtered_roughness(roughness,normal_variance);
}
