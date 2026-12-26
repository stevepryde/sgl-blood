// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Deformation's records in the scene source (scene::deformation), in words.
// A skinned vertex's influences: its four joints, then their weights.
static const uint INFLUENCE_WORDS=8u;
static const uint INFLUENCE_WEIGHTS=4u;
// A morph target's displacement of one vertex: position, normal, tangent.
static const uint MORPH_DELTA_WORDS=9u;
static const uint MORPH_DELTA_NORMAL=3u;
static const uint MORPH_DELTA_TANGENT=6u;
// The most morph targets a mesh has (content::deformation::MAX_MORPH_TARGETS).
static const uint DEFORM_MOST_MORPH_TARGETS=256u;
// A joint matrix, column-major.
static const uint JOINT_WORDS=16u;
// A deforming instance's vertex: its position, in one of two slots so that
// the last submitted frame's stays for motion; and its normal and tangent
// with handedness, in one.
static const uint DEFORMED_POSITION_WORDS=3u;
static const uint DEFORMED_NORMAL_WORDS=7u;
static const uint DEFORMED_TANGENT=3u;
// One mesh of one deforming instance for the deform stage: the mesh's vertex
// records, influences (zero when unskinned) and morph targets (their weight
// indices, then each target's displacement of every vertex), the instance's
// joint matrices and morph weights, where its deformed positions and
// normals of the mesh go, and the first of the stage's workgroups that
// deform it.
struct DeformDispatch {
 uint vertices;
 uint vertex_count;
 uint influences;
 uint morph_targets;
 uint morph_target_count;
 uint joints;
 uint weights;
 uint positions;
 uint normals;
 uint first_workgroup;
};
// The deform stage's one dispatch: its records and their workgroups.
struct DeformHeader {
 uint count;
 uint workgroups;
};
// The most steps a deform workgroup's binary search for its record takes
// (AR-12): each halves the records, so 32 end a search over a `u32` count.
static const uint DEFORM_SEARCH_STEPS=32u;
