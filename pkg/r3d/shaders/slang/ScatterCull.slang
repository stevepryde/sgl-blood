// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Lod.slang"
#include <sgl/color_space.slang>
#include "CullWidth.slang"
#include "Culling.slang"
#include "DrawInstance.slang"
#include "Scatter.slang"

// GPU rejection and compaction adapted from Wicked Engine (MIT)
// 4323a33c94d021d45404adaf863e9b01673ab365,
// WickedEngine/shaders/hairparticle_simulateCS.hlsl. D-253 rejects a
// spatial chunk before its lanes pull their immutable rows.
struct ScatterParams {
 float4 current; float4 previous;
 DrawCandidate candidate;
 uint count; uint levels; float radius; float displacement;
};
[[vk::binding(0, 0)]] ConstantBuffer<CullView> cull_view;
[[vk::binding(1, 0)]] StructuredBuffer<ScatterParams> params;
[[vk::binding(2, 0)]] StructuredBuffer<LodChain> cull_chains;
[[vk::binding(3, 0)]] StructuredBuffer<float4> scatter;
[[vk::binding(5, 0)]] RWStructuredBuffer<Atomic<uint>> commands;
[[vk::binding(7, 0)]] RWStructuredBuffer<DrawInstanceRecord> visible;
[[vk::binding(10, 0)]] Texture2D<float4> cull_pyramid;
[[vk::binding(11, 0)]] ConstantBuffer<CullOcclusion> cull_occlusion;
[[vk::constant_id(0)]] const bool late = false;
groupshared uint admitted;
bool scatter_admit(uint group,uint chunk) {
 let state=8u*params[0].levels+group;
 if (late && commands[state].load()==0u) {return false;}
 let at=5u*chunk;
 let a=scatter[1u+at].xyz;
 let alo=scatter[1u+at+3u].xyz;
 let alo2=scatter[1u+at+4u].xyz;
 let tail=asuint(scatter[1u+at+3u].w);
 let piv=scatter[1u+at+1u].xyz;
 // Exact monotone endpoint reconstruction guarantees every chunk pivot lies in
 // [box_lo, box_hi], preventing rounded anchor residuals from over-culling.
 let box_lo=scatter_add_tail3(-piv,a,alo,alo2,tail);
 let box_hi=scatter_add_tail3(piv,a,alo,alo2,tail);
 if (f32_mag(scatter[0].zw.y)!=0u) {
  let nearest=float3(
   f32_clamp_exact(params[0].current.x,box_lo.x,box_hi.x),
   f32_clamp_exact(params[0].current.y,box_lo.y,box_hi.y),
   f32_clamp_exact(params[0].current.z,box_lo.z,box_hi.z),
  );
  if (scatter_distance_cmp(nearest,params[0].current.xyz,scatter[0].zw.y,true)) {return false;}
 }
 if ((cull_view.flags&CULL_FRUSTUM)==0u) {return true;}
 let rad_env=params[0].radius*scatter[1u+at+2u].xyz;
 // Outward ULP margins absorb the <=0.5 ULP rounding of box_lo/box_hi and the
 // radius*envelope product + subtraction/addition without re-introducing anchor drift.
 let world_lo=f32_step_down3(f32_step_down3(box_lo)-f32_step_up3(rad_env));
 let world_hi=f32_step_up3(f32_step_up3(box_hi)+f32_step_up3(rad_env));
 let identity=float4x4(float4(1.,0.,0.,0.),float4(0.,1.,0.,0.),float4(0.,0.,1.,0.),float4(0.,0.,0.,1.));
 if (!cull_reaches(identity,world_lo,world_hi,float2(0.))) {return false;}
 if (late) {return !cull_occluded(cull_occlusion.current,identity,world_lo,world_hi,float2(0.));}
 if ((cull_occlusion.flags&OCCLUSION_EARLY)!=0u && cull_occluded(cull_occlusion.previous,identity,world_lo,world_hi,float2(0.))) {
   commands[state].store(1u);
   return false;
 }
 return true;
}
[shader("compute")]
[numthreads(CULL_WORKGROUP,1,1)]
void scatter_cull(uint3 wg : SV_GroupID,uint lane : SV_GroupIndex) {
 let group=wg.y*CULL_MAX_WORKGROUPS+wg.x;
 let chunk=params[0].candidate.object+group;
 let live=group<params[0].candidate.flags;
 if (lane==0u && live) {admitted=select(scatter_admit(group,chunk), 1u, 0u);}
 GroupMemoryBarrierWithGroupSync();
 if (!live || admitted==0u) {return;}
 let at_chunk=5u*chunk;
 let start=asuint(scatter[1u+at_chunk].w);
 let end=asuint(scatter[1u+at_chunk+1u].w);
 let i=start+lane;
 if (i>=end) {return;}
 let model=scatter_pose(i);
 if (f32_mag(scatter[0].zw.y)!=0u && scatter_distance_cmp(model[3].xyz,params[0].current.xyz,scatter[0].zw.y,false)) {return;}
 let chosen=cull_level(params[0].candidate,model);
 let lo=min(float3(0.),chosen.lo-params[0].displacement);
 let hi=max(float3(0.),chosen.hi+params[0].displacement);
 if ((cull_view.flags&CULL_FRUSTUM)!=0u && !cull_reaches(model,lo,hi,float2(0.))) {return;}
 var level=0u;
 if (chosen.level!=NO_LEVEL) {level=chosen.level+1u;}
 if (level>=params[0].levels) {return;}
 let command=level+select(late, params[0].levels, 0u);
 let at=4u*command;
 let triangles=commands[at].load()/3u;
 if (triangles==0u) {return;}
 // Exactly one invocation per placement in the winding, at most one
 // increment in one region. Each region holds params[0].count records.
 let slot=commands[at+1u].add(1u);
 let first_vertex=select(chosen.mesh==params[0].candidate.mesh, params[0].candidate.positions, NO_POSITIONS);
 visible[command*params[0].count+slot]=DrawInstanceRecord(i,chosen.mesh,0u,triangles,first_vertex);
}
