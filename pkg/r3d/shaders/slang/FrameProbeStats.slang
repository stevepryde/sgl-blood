// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The frame probe's counters (stages/frame_probe.rs): 32 words for each
// observed stage, the primary raster's coverage in words 24 to 28.
[[vk::binding(2, 0)]] RWStructuredBuffer<Atomic<uint>> stats;
