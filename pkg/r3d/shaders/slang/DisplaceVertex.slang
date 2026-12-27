// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Dimensions.slang"
#include "Packing.slang"
#include "Srgb.slang"
#include "PackedVertex.slang"
#include "RasterPackedVertex.slang"
#include "SceneSource.slang"
#include "Displace.slang"
#include "Finite.slang"
#include "ViewDepth.slang"
#include "ShaderTypes.slang"
#include "ShaderFilter.slang"
#include "ShaderSceneDepth.slang"
#include "Game.slang"

[[vk::binding(2, 0)]] ConstantBuffer<ShaderParams> sgl_vertex_params;
float4 sgl_vec4(uint at) {
 return asfloat(uint4(sgl_words[at],sgl_words[at+1u],sgl_words[at+2u],sgl_words[at+3u]));
}

// Evaluate the same rest vertex as the raster pass. Only position changes
// in the ray stream. A rejected displacement must stay within the BVH.
[shader("compute")]
[numthreads(64,1,1)]
void sgl_displace(uint3 id : SV_DispatchThreadID,uint3 grid : SV_GroupThreadID) {
#ifdef SGL_NATIVE_SPIRV
 grid=dispatch_grid();
#endif
 let i=id.x+id.y*grid.x*64u;
 if (i>=sgl_job.count) {return;}
 let mesh=sgl_job.mesh;
 let at=sgl_words[mesh+SCENE_MESH_VERTICES]+i*PACKED_VERTEX_WORDS;
 let dst=sgl_job.vertices+i*PACKED_VERTEX_WORDS;
 let f=sgl_words[at+PACKED_VERTEX_FRAME];
 let h=sgl_words[at+PACKED_VERTEX_FRAME_HANDED];
 let u=sgl_words[at+PACKED_VERTEX_UV];
 let c=sgl_words[at+PACKED_VERTEX_COLOR];
 let frame=packed_vertex_frame(f,h);
 let uv=packed_vertex_uv(u,sgl_vec4(mesh+SCENE_MESH_UV_RECT));
 var data=float4(0.);
 let stream=sgl_words[mesh+SCENE_MESH_SHADER_DATA];
 if (stream!=0u) {data=sgl_vec4(stream+i*SCENE_SHADER_DATA_WORDS);}
 let rest=MaterialVertex(sgl_point(at),frame.normal,frame.tangent,uv,packed_vertex_color(c),data,float4(0.));
 let ctx=VertexContext(sgl_job.model,sgl_job.instance,sgl_job.time,sgl_job.phase,false);
 let p=material_vertex(rest,ctx,sgl_vertex_params).position;
 let valid=all_finite(float4(p,0.)) && all(p>=rest.position-sgl_job.bound) && all(p<=rest.position+sgl_job.bound);
 let bits=asuint(select(valid,p,rest.position));
 sgl_words[dst]=bits.x;
 sgl_words[dst+1u]=bits.y;
 sgl_words[dst+2u]=bits.z;
 sgl_words[dst+PACKED_VERTEX_FRAME]=f;
 sgl_words[dst+PACKED_VERTEX_FRAME_HANDED]=h;
 sgl_words[dst+PACKED_VERTEX_UV]=u;
 sgl_words[dst+PACKED_VERTEX_COLOR]=c;
}
