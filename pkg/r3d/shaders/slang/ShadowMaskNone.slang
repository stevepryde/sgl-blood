// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The mask provider of every lit program but the opaque stage's lighting
// pass while ray-traced shadows run (the architecture's Geometry
// pipelines): the fused pass, probe captures, blended surfaces, ray hits
// and the fog, which hold no slot and take every light's shadow from the
// maps. A program composes exactly one provider (shadow_mask.wgsl being
// the other); it depends on the modules that call it, never they on it.
float camera_shadow_mask(uint key,float2 pixel) {
 return SHADOW_MASK_NO_SLOT;
}
