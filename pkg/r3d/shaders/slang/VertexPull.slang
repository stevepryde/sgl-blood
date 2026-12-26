// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once

// A GPU-built draw's vertex past its instance's triangles: a fixed finite
// point outside the clip volume on every side (x, y, and depth past w),
// where Bevy 9d12036's meshlet raster emits a NaN
// (crates/bevy_pbr/src/meshlet/visibility_buffer_hardware_raster.wesl
// 31-54, 69-83), which WGSL leaves indeterminate and Metal's fast math may
// fold. A triangle past the count has all three vertices there, so it has
// no area either.

// The index, relative to its mesh's indices, of draw vertex `vertex` of
// `drawn`: a CPU-built draw draws a mesh's own index range from first
// index zero, a GPU-built one a section's from its first index.
uint drawn_index(DrawInstance drawn,uint vertex) {
 return drawn.first_index+vertex;
}
// The vertex that index `index`, relative to its mesh's indices, of the mesh
// whose record is at `mesh` names.
uint scene_pulled_vertex(uint mesh,uint index) {
 return scene_source[scene_source[mesh+SCENE_MESH_INDICES]+index];
}
