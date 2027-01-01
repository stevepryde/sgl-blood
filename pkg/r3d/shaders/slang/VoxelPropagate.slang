// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/color_space.slang>
#include "RasterPackedVertex.slang"

#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
#include "RoundEven.slang"
#include "DynamicGi.slang"
#include "VoxelSurface.slang"
#include "Fog.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "ProbeSampling.slang"
#include "LightRecords.slang"
#include "Clusters.slang"
#include "DecalRecords.slang"
#include "BindLit.slang"
#include "RasterBindLit.slang"

#include "DecalAtlas.slang"
#include "Decals.slang"
#include "VoxelMaterial.slang"
#include "VolumeShare.slang"
#include "VoxelCones.slang"

// One Jacobi step. D is immutable, including its directional mips.
// No sky term here: it entered D in the direct pass.
[[vk::binding(1, 1)]] StructuredBuffer<VoxelSurface> surfaces;
[[vk::binding(2, 1)]] [format("rgba16f")] WTexture3D<float4> output_mip;
[[vk::binding(3, 1)]] Texture3D<float4> direct_light;
[shader("compute")]
[numthreads(GI_FACE_GROUP,1,1)]
void propagate(uint3 lane : SV_DispatchThreadID) {
 let id=face_position(lane.x);
 if (id.x==0xffffffffu) { return; }
 let value=direct_light[id];

 let g=frame.dynamic_gi;
 let c=id.y/asuint(g.eye_n.w);
 let f=id.x/asuint(g.eye_n.w);
 let q=id%uint3(asuint(g.eye_n.w));
 let grid=g.cascades[c];
 let p=grid.origin_cell.xyz+(float3(q)+.5)*grid.origin_cell.w;
 let s=surfaces[voxel_index(g,c,q)];
 let albedo=unpack4x8unorm(s.albedo_opacity[f]).rgb;
 let lit=(s.caster[1u]&(1u<<(16u+f)))!=0u;
 let m=voxel_material(p,f,grid.origin_cell.w,albedo,lit);
 if (!any(m.rho>float3(0.))) {
  output_mip.Store(id, value);
  return;
 }
 let reflected=voxel_diffuse(direct_light,linear_sampler,g,p,m.normal,m.geometry);
 output_mip.Store(id, float4(min(float3(65504.),value.rgb+value.a*m.rho*reflected.rgb),value.a));
}
