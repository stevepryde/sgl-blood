// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Velvet uses DiligentFX Hydrogent's perceptual limit (see velvet.rs).
// Selection, trace, temporal pass and resolve read it here. Composition and
// mip allocation use the Rust twin, velvet::ROUGHNESS_CUTOFF.
static const float ROUGHNESS_CUTOFF= 0.4;
