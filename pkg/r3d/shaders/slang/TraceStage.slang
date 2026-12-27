// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 1, binding 2 is the scene instance buffer.
[[vk::binding(0, 7)]] StructuredBuffer<uint> sgl_sizes;
#define INSTANCE_SIZE_INDEX 0
#include "Trace.slang"
#define CUSTOM_COSTS
#include "SceneRayCosts.slang"
