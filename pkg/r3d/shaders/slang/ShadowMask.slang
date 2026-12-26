// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The mask provider of the opaque stage's lighting pass while ray-traced
// shadows run (the architecture's Geometry pipelines): the ray-traced
// shadow stage's visibility of a light at the camera's pixel, where a slot
// holds the light, which the lit library takes through the one
// shadow-opacity blend in place of the light's map, as Wicked Engine
// 2ff1d9e's lighting multiplies a light by its mask under
// SHADOW_MASK_ENABLED and never for TRANSPARENT (lightingHF.hlsli 58–85;
// MIT, ../../LICENSE-wicked.txt). Every other lit program composes
// shadow_mask_none.wgsl instead; a program composes exactly one. It
// depends on the modules that call it, never they on it.
// The visibility of the light `key` names (SHADOW_MASK_DIRECTIONAL, or a
// scene light's index) at the camera's `pixel`, or SHADOW_MASK_NO_SLOT
// where no slot holds it.
float camera_shadow_mask(uint key,float2 pixel) {
 if (!SGL_SHADOW_MASK) { return SHADOW_MASK_NO_SLOT; }
 let slot=shadow_mask_slot_of(key);
 if (slot>=RT_SHADOW_LIGHTS) {
  return SHADOW_MASK_NO_SLOT;
 }
 let texel=shadow_mask[uint3(int2(pixel),int(shadow_mask_layer(slot)))];
 return texel[shadow_mask_channel(slot)];
}
