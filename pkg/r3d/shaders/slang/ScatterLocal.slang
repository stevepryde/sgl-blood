// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Indexed positions are bound starting at the mesh's first vertex.
DrawInstance scatter_local(uint i) {
 return DrawInstance(i,scatter_eyes[0].mesh,0u,0u,0u);
}
[shader("vertex")]
float4 scatter_local_vs(float3 p : TEXCOORD0,uint i : SV_VulkanInstanceID,uint v : SV_VertexID) : SV_Position {
 return indexed_caster_clip(p,scatter_local(i),v);
}
[shader("vertex")]
MaskedCaster scatter_local_masked_vs(float3 p : TEXCOORD0,uint i : SV_VulkanInstanceID,uint v : SV_VertexID) {
 return masked_caster_vertex(p,scatter_local(i),v);
}
