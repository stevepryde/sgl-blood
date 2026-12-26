// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The shader provider of a program that composes no game shader
// (shader_contract.wgsl): its functions return their argument, so a
// material without a shader takes SGL3D's one vertex and surface path
// unchanged. A program composes it with shader_inputs_none.wgsl, or a
// game's module with shader_inputs_bound.wgsl.
struct ShaderParams {
 float4 unused;
};
MaterialVertex material_vertex(MaterialVertex v,VertexContext ctx,ShaderParams params) {
 return v;
}
MaterialSurface material_surface(MaterialSurface s,SurfaceContext ctx,ShaderParams params) {
 return s;
}
