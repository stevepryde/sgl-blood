// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The ray-traced shadow stage's slots and its mask's layout (the
// architecture's Ray-traced shadows), which the stage writes and the
// opaque stage's lighting pass reads (shadow_mask.wgsl). Rust mirror:
// shading::shadow_mask; the layout test compares the two.
//
// The mask holds RT_SHADOW_LIGHTS slots, Wicked Engine 2ff1d9e's
// MAX_RTSHADOWS (screenspaceshadowCS.hlsl 9; MIT, ../../LICENSE-wicked.txt):
// slot 0 the directional light with the frame's cascades, slots 1 to 15
// casting scene lights. At full resolution it is an Rgba8Unorm array of
// four layers, slot s in channel s % 4 of layer s / 4, where Wicked's
// R8_UNORM array, not a wgpu storage format, holds one slot a layer.

// Slot 0's key while the frame's shadowed directional light (the one with
// DIRECTIONAL_LIGHT_SHADOW, which has the cascades) holds it; slots 1 to
// 15 hold scene lights by their index.
static const uint SHADOW_MASK_DIRECTIONAL=0xfffffffeu;
// What a mask provider (camera_shadow_mask) returns for a light no slot
// holds: the light takes its shadow from the maps.
static const float SHADOW_MASK_NO_SLOT=-1.;

static const uint RT_SHADOW_LIGHTS=16u;

// The mask's layers, four slots a layer.
static const uint SHADOW_MASK_LAYERS=RT_SHADOW_LIGHTS/4u;

// The slot table: each slot's key, four to a vector, and the slots whose
// history restarts this frame because another light took them.
struct ShadowMaskSlots {
 uint4 lights[4];
 // Bit s: slot s's history restarts.
 uint restart;
};

uint4 shadow_mask_layer_slots(uint layer) {
 return uint4(layer*4u)+uint4(0u,1u,2u,3u);
}
