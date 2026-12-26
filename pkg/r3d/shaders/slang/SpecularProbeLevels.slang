// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A baked specular probe's mip chain (content/baked_specular_probe.rs
// `LEVELS`): mip i holds perceptual roughness i / (SPECULAR_PROBE_LEVELS - 1),
// as Filament's cmgen and Bevy store specular probes (lod = perceptual
// roughness * max lod).
static const uint SPECULAR_PROBE_LEVELS=7u;

// The perceptual roughness mip `level` holds.
float specular_probe_roughness(uint level) {
 return float(level)/float(SPECULAR_PROBE_LEVELS-1u);
}

float specular_probe_lod(float roughness) {
 return roughness*float(SPECULAR_PROBE_LEVELS-1u);
}
