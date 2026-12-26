// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// One instance of a scene geometry draw (shading::vertex::DrawInstance),
// stepped per instance from a draw list's draw instances: the index of the
// instance's object record, the drawn mesh's record in the scene source, the
// first index it draws, relative to its mesh's indices, and its triangles,
// past which a GPU-built draw's vertices are dummies, and the base vertex a
// caster of it adds to its vertex indices to reach its position in its
// positions slab (NO_POSITIONS for a GPU-built draw of a mesh without one).
// A draw of many instances reaches each one's record through it. The cull
// stage writes a GPU-built view's into its cluster list, so the struct is
// declared here, apart from any binding.
struct DrawInstance {
 [[vk::location(1)]] uint object : TEXCOORD1;
 [[vk::location(2)]] uint mesh : TEXCOORD2;
 [[vk::location(3)]] uint first_index : TEXCOORD3;
 [[vk::location(4)]] uint triangles : TEXCOORD4;
 [[vk::location(5)]] uint first_vertex : TEXCOORD5;
};
// Storage-buffer layout for compute culling (no vertex-input location semantics
// so WGSL does not emit duplicate @location(0) attributes on storage structs).
struct DrawInstanceRecord {
 uint object;
 uint mesh;
 uint first_index;
 uint triangles;
 uint first_vertex;
};
// DrawInstance.first_vertex of a GPU-built draw whose mesh has no positions
// in a slab, whose casters pull them from the scene source.
static const uint NO_POSITIONS=4294967295u;
