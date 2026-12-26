// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Wicked Engine 4323a33 (MIT), WickedEngine/shaders/vxgi_temporalCS.hlsl:
// opposing signed axes in +X, -X, +Y, -Y, +Z, -Z order.
static const uint VOXEL_CASCADES = 4u;
struct VoxelCascadeUniform {
 float4 origin_cell;
 uint4 wrap_pad;
};
struct VoxelGiUniform {
 float4 eye_n;
 uint count; uint cones; uint steps; uint pad;
 VoxelCascadeUniform cascades[VOXEL_CASCADES];
};

static const uint VOXEL_BRICK = 8u;

static const uint VOXEL_FACES = 6u;

float4 voxel_over(float4 front,float4 back) {
 return front+(1.-front.a)*back;
}
