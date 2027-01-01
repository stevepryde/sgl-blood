// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "ReflectionGbuffer.slang"
#include "PlanarCoverage.slang"

// SGL3D's surface (the Surface contract, specs/sgl3d-architecture.md: the
// receiver layer where a receiver is nearer than the opaque surface, else the
// G-buffer) as the inputs of Godot's screen-space reflections (velvet.rs), at
// full resolution: Godot's normal-roughness buffer (view-space normal packed
// x0.5+0.5, perceptual roughness) and, traced at full size, its reversed-Z
// depth buffer as the hierarchy's first level (inputs_full). Traced at half
// size the hierarchy starts at the downsample, which reads the surface depth
// itself, as the resolve does, so inputs_half writes no copy of it.
[[vk::binding(0, 0)]] Texture2D<float4> stable_normal;
[[vk::binding(1, 0)]] Texture2D<float4> stable_material;
[[vk::binding(2, 0)]] Texture2D<float4> stable_f0;
[[vk::binding(3, 0)]] DepthTexture2D surface_depth;
// SGL3D's view matrix.
[[vk::binding(4, 0)]] ConstantBuffer<float4x4> view;
[[vk::binding(5, 0)]] [format("rgba16f")] WTexture2D<float4> normal_roughness;
[[vk::binding(6, 0)]] [format("r32f")] WTexture2D<float4> depth;
[[vk::binding(7, 0)]] DepthTexture2D opaque_depth;
[[vk::binding(8, 0)]] Texture2D<float4> surface_receivers;
// The planar coverage mask (planar_coverage.wgsl): where a planar
// reflector's surface is the surface, its reflection is the reflector's
// picture, which the planar method writes over Velvet's result.
[[vk::binding(9, 0)]] Texture2D<float4> reflector_coverage;

// Writes pixel `p`'s normal-roughness and returns its surface depth.
float write_normal_roughness(int2 p) {
 let d=surface_depth[p];
 // The traced lobe's normal and perceptual roughness; an unlit surface's 1
 // is never traced.
 let lobe=gbuffer_surface_lobe(d,opaque_depth[p],surface_receivers[p],stable_normal[p],stable_material[p],stable_f0[p]);
 let normal_view=normalize((mul(float4(lobe.normal,0.),view)).xyz);
 // A planar reflector's surface is not traced either: it takes that
 // roughness.
 let roughness=select(planar_coverage_place(reflector_coverage,p)!=0u, 1., lobe.roughness);
 normal_roughness.Store(p, float4(normal_view*.5+.5,roughness));
 return d;
}
[shader("compute")]
[numthreads(8,8,1)]
void inputs_full(uint3 id : SV_DispatchThreadID) {
 if (any(id.xy>=textureDimensions(normal_roughness))) {
  return;
 }
 let p=int2(id.xy);
 // Infinite reversed-Z: the sky is 0, as Godot's reversed-Z background.
 depth.Store(p, float4(write_normal_roughness(p),0.,0.,0.));
}
[shader("compute")]
[numthreads(8,8,1)]
void inputs_half(uint3 id : SV_DispatchThreadID) {
 if (any(id.xy>=textureDimensions(normal_roughness))) {
  return;
 }
 write_normal_roughness(int2(id.xy));
}
