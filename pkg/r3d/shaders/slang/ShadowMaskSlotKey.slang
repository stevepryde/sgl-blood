// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The key a slot of the slot table holds (shadow_mask_slots.wgsl). Reads
// `shadow_mask_slots`, which the program's bindings declare: the lighting
// pass's (bind_shadow_mask.wgsl) or the ray-traced shadow stage's own.
// The key slot `slot` holds: SHADOW_MASK_EMPTY, SHADOW_MASK_DIRECTIONAL or
// a scene light's index.

// The slot that holds `key`, RT_SHADOW_LIGHTS for none: a key is in at most
// one slot, so the table's four vectors are compared whole and the one
// that holds it gives its lane.
uint shadow_mask_slot_of(uint key) {
 for (var layer=0u;layer<SHADOW_MASK_LAYERS;layer++) {
  let found=shadow_mask_slots.lights[layer]==uint4(key);
  if (any(found)) {
#ifdef SGL_NATIVE_SPIRV
   // Avoid the optional integer dot-product capability on Vulkan 1.3.
   let slots=select(found, shadow_mask_layer_slots(layer), uint4(0u));
   return slots.x+slots.y+slots.z+slots.w;
#else
   return dot(select(found, shadow_mask_layer_slots(layer), uint4(0u)),uint4(1u));
#endif
  }
 }
 return RT_SHADOW_LIGHTS;
}

// The mask's layer that holds slot `slot`, and its channel there; and the
// slots layer `layer` holds, by channel. The slot table's vectors and the
// stage's packed words hold the slots as the layers do.
uint shadow_mask_layer(uint slot) {
 return slot/4u;
}
uint shadow_mask_channel(uint slot) {
 return slot%4u;
}

// The key a slot of the slot table holds (shadow_mask_slots.wgsl). Reads
// `shadow_mask_slots`, which the program's bindings declare: the lighting
// pass's (bind_shadow_mask.wgsl) or the ray-traced shadow stage's own.
// The key slot `slot` holds: SHADOW_MASK_EMPTY, SHADOW_MASK_DIRECTIONAL or
// a scene light's index.
uint shadow_mask_slot_key(uint slot) {
 return shadow_mask_slots.lights[shadow_mask_layer(slot)][shadow_mask_channel(slot)];
}
