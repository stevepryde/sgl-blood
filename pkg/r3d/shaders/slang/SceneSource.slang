// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once

// The scene source's layout: a header, then the ranges content owns
// (scene::rays): each image's levels, each material's record, each model's
// consecutive mesh records, each mesh's section table, packed vertices
// (packed_vertex.wgsl) and indices, a deforming model's influences and morph
// targets, a deforming instance's joint matrices, morph weights and
// deformed vertices (deformation.wgsl). The BVH roots alone address
// scene_instances, where both levels of the portable hierarchy live.
// Word 0 starts no record, so a zero image or BVH root word means none.
// The header's words: the enabled material visibility groups and the
// instance BVHs' roots.
static const uint SCENE_HEADER_VISIBILITY_MASK=0u;
static const uint SCENE_HEADER_STATIC_ROOT=1u;
static const uint SCENE_HEADER_MOVING_ROOT=2u;
// An image's: its size and format; the levels each of its chains holds,
// level 0 among them (1: level 0 alone); the words past its first where
// its colour chain's (sRGB, averaged in linear light) and its data chain's
// (averaged as stored) level 1 start, 0 for a use it has no chain for;
// then level 0 row by row. RGBA8 uses one word per texel, linear HDR
// two half pairs per texel and BC7 four words per 4×4 block. A chain's levels follow one another the same way, each
// half the one above's size, at least 1 texel a side.
static const uint SCENE_IMAGE_WIDTH=0u;
static const uint SCENE_IMAGE_HEIGHT=1u;
static const uint SCENE_IMAGE_FORMAT=2u;
static const uint SCENE_IMAGE_LEVELS=3u;
static const uint SCENE_IMAGE_COLOR_CHAIN=4u;
static const uint SCENE_IMAGE_DATA_CHAIN=5u;
static const uint SCENE_IMAGE_TEXELS=6u;
static const uint SCENE_IMAGE_BC7=1u;
static const uint SCENE_IMAGE_HDR=2u;
// The most levels an image's chain holds: a 16384-texel side's
// (`content::load_budget::MAX_IMAGE_SIDE`).
static const uint SCENE_IMAGE_MOST_LEVELS=15u;
// A mesh record's: its packed vertices', indices' and material record's
// words; its first vertex among its model's, where a deforming instance's
// vertices of it start (deformation.wgsl); the rectangle its packed
// UVs span (min in xy, extent in zw); its section table's first word
// and section count; the first words of its shader data
// (PreparedModel::with_shader_data) and second UV set. An absent stream
// has offset zero and its vertices read zero.
static const uint SCENE_MESH_WORDS=12u;
static const uint SCENE_MESH_VERTICES=0u;
static const uint SCENE_MESH_INDICES=1u;
static const uint SCENE_MESH_MATERIAL_WORD=2u;
static const uint SCENE_MESH_FIRST_VERTEX=3u;
static const uint SCENE_MESH_UV_RECT=4u;
static const uint SCENE_MESH_SECTIONS=8u;
static const uint SCENE_MESH_SECTION_COUNT=9u;
static const uint SCENE_MESH_SHADER_DATA=10u;
static const uint SCENE_MESH_UV1=11u;
// A mesh's second UV set: the rectangle its packed UVs span (min in xy,
// extent in zw), then a word a vertex, packed as its first set's is
// (packed_vertex_uv).
static const uint SCENE_UV1_RECT=0u;
static const uint SCENE_UV1_VERTICES=4u;
// A vertex's shader data: four f32 words.
static const uint SCENE_SHADER_DATA_WORDS=4u;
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

// A material record's: its values (material.wgsl's Material, each member's
// word, its maps' sampler states among them), then its textures' image words,
// its binding flags, the word of its map bindings past the
// record's sixteen (material_more_map_*) and each map binding's transform
// (map_uv.wgsl's MapUv, SCENE_MAP_UV_WORDS each, its rows' words).
static const uint SCENE_MATERIAL_BASE=0u;
static const uint SCENE_MATERIAL_EMISSION=4u;
static const uint SCENE_MATERIAL_ENVIRONMENT_SCALE=7u;
static const uint SCENE_MATERIAL_METALLIC=8u;
static const uint SCENE_MATERIAL_ROUGHNESS=9u;
static const uint SCENE_MATERIAL_COAT=10u;
static const uint SCENE_MATERIAL_COAT_ROUGHNESS=11u;
static const uint SCENE_MATERIAL_NORMAL_SCALE=12u;
static const uint SCENE_MATERIAL_BUMP_SCALE=13u;
static const uint SCENE_MATERIAL_ANISOTROPY_STRENGTH=14u;
static const uint SCENE_MATERIAL_ANISOTROPY_ROTATION=15u;
static const uint SCENE_MATERIAL_ALPHA_CUTOFF=16u;
static const uint SCENE_MATERIAL_VISIBILITY_GROUP=17u;
static const uint SCENE_MATERIAL_FLAGS=18u;
static const uint SCENE_MATERIAL_OCCLUSION_STRENGTH=19u;
static const uint SCENE_MATERIAL_SPECULAR_F0=20u;
static const uint SCENE_MATERIAL_SPECULAR=23u;
static const uint SCENE_MATERIAL_NORMAL_LAYERS=24u;
static const uint SCENE_MATERIAL_MAPS=32u;
static const uint SCENE_MATERIAL_COAT_NORMAL_SCALE=33u;
static const uint SCENE_MATERIAL_IRIDESCENCE=34u;
static const uint SCENE_MATERIAL_IRIDESCENCE_IOR=35u;
static const uint SCENE_MATERIAL_IRIDESCENCE_THICKNESS=36u;
static const uint SCENE_MATERIAL_MAP_UV_BITS=38u;
static const uint SCENE_MATERIAL_TOON_SHADOW=39u;
static const uint SCENE_MATERIAL_ATTENUATION=40u;
static const uint SCENE_MATERIAL_TRANSMISSION=43u;
static const uint SCENE_MATERIAL_THICKNESS=44u;
static const uint SCENE_MATERIAL_IOR=45u;
static const uint SCENE_MATERIAL_DISPERSION=46u;
static const uint SCENE_MATERIAL_TOON_RIM=47u;
static const uint SCENE_MATERIAL_SHEEN=48u;
static const uint SCENE_MATERIAL_SHEEN_ROUGHNESS=51u;
static const uint SCENE_MATERIAL_DIFFUSE_TRANSMISSION_COLOR=52u;
static const uint SCENE_MATERIAL_DIFFUSE_TRANSMISSION=55u;
static const uint SCENE_MATERIAL_MAP_SAMPLERS=56u;
static const uint SCENE_MATERIAL_TEXTURES=60u;
static const uint SCENE_MATERIAL_BINDING_FLAGS=79u;
static const uint SCENE_MATERIAL_MORE_MAPS=80u;
static const uint SCENE_MATERIAL_MAP_UVS=81u;
static const uint SCENE_MAP_UV_WORDS=8u;
static const uint SCENE_MAP_UV_U=0u;
static const uint SCENE_MAP_UV_V=4u;
// A normal layer's (material.wgsl's NormalLayer): its words, each member's
// word.
static const uint SCENE_NORMAL_LAYER_WORDS=4u;
static const uint SCENE_NORMAL_LAYER_CYCLES=0u;
static const uint SCENE_NORMAL_LAYER_SCALE=2u;
static const uint SCENE_NORMAL_LAYER_STRENGTH=3u;
// Each texture's index in the record's texture words: the first
// SCENE_TEXTURES, which `SceneMaterial::textures` holds for every hit, then
// the occlusion and specular maps', which a hit reads only where the
// record's bit says the map is in effect (scene_material_texture).
static const uint SCENE_TEXTURES=16u;
static const uint SCENE_TEXTURE_BASE=0u;
static const uint SCENE_TEXTURE_METALLIC_ROUGHNESS=1u;
static const uint SCENE_TEXTURE_EMISSION=2u;
static const uint SCENE_TEXTURE_NORMAL=3u;
static const uint SCENE_TEXTURE_BUMP=4u;
static const uint SCENE_TEXTURE_ANISOTROPY=5u;
static const uint SCENE_TEXTURE_CLEARCOAT=6u;
static const uint SCENE_TEXTURE_COAT_ROUGHNESS=7u;
static const uint SCENE_TEXTURE_COAT_NORMAL=8u;
static const uint SCENE_TEXTURE_IRIDESCENCE=9u;
static const uint SCENE_TEXTURE_IRIDESCENCE_THICKNESS=10u;
static const uint SCENE_TEXTURE_SHEEN_COLOR=11u;
static const uint SCENE_TEXTURE_SHEEN_ROUGHNESS=12u;
static const uint SCENE_TEXTURE_DIFFUSE_TRANSMISSION=13u;
static const uint SCENE_TEXTURE_DIFFUSE_TRANSMISSION_COLOR=14u;
static const uint SCENE_TEXTURE_THICKNESS=15u;
static const uint SCENE_TEXTURE_OCCLUSION=16u;
static const uint SCENE_TEXTURE_SPECULAR=17u;
static const uint SCENE_TEXTURE_SPECULAR_COLOR=18u;
// A leaf primitive's inline geometry and identity: precomputed (v0, e1, e2)
// in model space plus (mesh, triangle), eliminating dependent index/vertex
// pointer chases during traversal.
static const uint SCENE_BVH_PRIMITIVE_WORDS=11u;
static const uint SCENE_BVH_PRIMITIVE_V0=0u;
static const uint SCENE_BVH_PRIMITIVE_MESH=3u;
static const uint SCENE_BVH_PRIMITIVE_E1=4u;
static const uint SCENE_BVH_PRIMITIVE_TRIANGLE=7u;
static const uint SCENE_BVH_PRIMITIVE_E2=8u;
