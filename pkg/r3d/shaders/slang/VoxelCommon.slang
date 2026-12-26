// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Each dirty brick is a distinct logical 8^3 tile. The binding window
// advances in whole batches while scratch starts at zero each time.
struct DirtyBrick { uint3 base; uint cascade;};
[[vk::binding(0, 0)]] ConstantBuffer<VoxelGiUniform> grid;
[[vk::binding(1, 0)]] StructuredBuffer<DirtyBrick> bricks;
[[vk::binding(2, 0)]] RWStructuredBuffer<Atomic<uint>> sums;

// Nine two-word sums: covered area, emitting area, caster area, albedo RGB and
// emission RGB (scaled by 256 for sub-integer slivers). Each HDR term
// is below 2^40, giving >16.7M full-coverage max-HDR (65408) triangles
// per voxel face before 64-bit wrap. Resolve runs after all carries.
// Two extra words bound the closest emitting depth and farthest
// non-emitting depth along the signed face.
static const uint VOXEL_SUM_WORDS = 20u;
uint scratch_base(uint b,uint3 q) {
 return VOXEL_SUM_WORDS*VOXEL_FACES*(q.x+VOXEL_BRICK*(q.y+VOXEL_BRICK*(q.z+VOXEL_BRICK*b)));
}
static const float AREA_UNITS = 65535.;

// One slot for every possible 64-triangle section chunk and brick in this batch.
// Flatten the rows of the indirect dispatch at WebGPU's default limit.
static const uint VOXEL_ROWS = 65535u;
static const uint VOXEL_TRI_GROUP = 64u;
static const uint LARGE_JOB_CAPACITY = 65536u;
struct SectionRef { uint object; uint mesh; uint section; uint displaced;};

// Allow roundoff in transformed cell bounds and projected edge products.
static const float VOXEL_EPS = 16.*1.192092896e-7;

struct VoxelDispatches {
 uint tri_x; uint tri_y; uint tri_z; uint pad0;
 uint large_x; uint large_y; uint large_z; uint pad1;
};
[[vk::binding(4, 0)]] StructuredBuffer<uint> sections;
[[vk::binding(6, 0)]] RWStructuredBuffer<Atomic<uint>> jobs;
[[vk::binding(7, 0)]] RWStructuredBuffer<Atomic<uint>> large_jobs;

// Section references follow the count word. Job pairs begin at byte 8.
SectionRef section_at(uint i) {
 uint at=1u+4u*i;
 return SectionRef(sections[at],sections[at+1u],sections[at+2u],sections[at+3u]);
}
