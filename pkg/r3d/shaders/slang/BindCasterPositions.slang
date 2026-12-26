// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 3 of a GPU-built directional cascade's casters, which the executor
// binds per set (view::draw_list::gpu): the positions slab its set's meshes
// hold their positions in (scene::geometry), each a CasterVertex of
// CASTER_VERTEX_WORDS f32, as a CPU-built caster list's vertex buffer holds
// them. Rust layout: shading::bind::caster_positions.
static const uint CASTER_VERTEX_WORDS=3u;
[[vk::binding(0, 3)]] StructuredBuffer<float> caster_positions;
