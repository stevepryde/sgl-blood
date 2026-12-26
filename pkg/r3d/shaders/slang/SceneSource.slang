// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once

// A mesh record's: its packed vertices', indices' and material record's
// words; its first vertex among its model's, where a deforming instance's
// vertices of it start (deformation.wgsl); the rectangle its packed
// UVs span (min in xy, extent in zw); its section table's first word
// and section count; the first words of its shader data
// (PreparedModel::with_shader_data) and second UV set. An absent stream
// has offset zero and its vertices read zero.

static const uint SCENE_MESH_VERTICES=0u;
static const uint SCENE_MESH_INDICES=1u;

static const uint SCENE_MESH_FIRST_VERTEX=3u;

static const uint SCENE_MESH_SECTIONS=8u;
static const uint SCENE_MESH_SECTION_COUNT=9u;

// A section table entry's: a leaf of the mesh's range hierarchy, at most
// SECTION_VERTICES / 3 triangles in the mesh's own order: its bounds in the
// model's space, min then max, its first index, relative to its mesh's
// indices, and its triangles, with SCENE_SECTION_PAIRED where they pair
// (scene::rays::model::SECTION_PAIRED).
static const uint SCENE_SECTION_WORDS=8u;
static const uint SCENE_SECTION_MIN=0u;
static const uint SCENE_SECTION_MAX=3u;
static const uint SCENE_SECTION_FIRST_INDEX=6u;
static const uint SCENE_SECTION_TRIANGLES=7u;
static const uint SCENE_SECTION_PAIRED=2147483648u;
