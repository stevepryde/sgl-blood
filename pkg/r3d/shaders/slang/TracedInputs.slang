// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "ReflectionGbuffer.slang"
#include "PlanarCoverage.slang"

// SGL3D's surface (the Surface contract, specs/sgl3d-architecture.md: the
// receiver layer where a receiver is nearer than the opaque surface, else the
// G-buffer) as the normal and material Crystal SSR traces from
// (traced_inputs.rs). It reads the surface's depth and motion as they are.
[[vk::binding(0, 0)]] Texture2D<float4> stable_normal;
[[vk::binding(1, 0)]] Texture2D<float4> stable_material;
[[vk::binding(2, 0)]] Texture2D<float4> stable_f0;
[[vk::binding(3, 0)]] DepthTexture2D surface_depth;
[[vk::binding(4, 0)]] DepthTexture2D opaque_depth;
[[vk::binding(5, 0)]] Texture2D<float4> surface_receivers;
// The planar coverage mask (planar_coverage.wgsl): where a planar
// reflector's surface is the surface, its reflection is the reflector's
// picture, which the planar method writes over the effect's result.
[[vk::binding(6, 0)]] Texture2D<float4> reflector_coverage;
// The world normal in [-1, 1] (pNormalBufferSRV, read as .xyz) of the lobe
// the surface traces, the coat of a coated surface, else the base, and that
// lobe's perceptual roughness in alpha (pMaterialBufferSRV, RoughnessChannel
// 3, IsRoughnessPerceptual): the G-buffer's 8-bit unorm or the receiver
// layer's binary16, kept in binary16 so DiligentFX's traced test (roughness
// <= threshold, DFX-62) takes no second 8-bit quantization. The roughness is
// negative where no lobe is traced (DFX-71): the sky, an unlit surface and a
// planar reflector's. The normal stays, as a ray that hits the surface reads
// it.
[[vk::binding(7, 0)]] [format("rgba16f")] WTexture2D<float4> traced_normal_roughness;
[shader("compute")]
[numthreads(8,8,1)]
void pack_traced_inputs(uint3 id : SV_DispatchThreadID) {
 if (any(id.xy>=textureDimensions(traced_normal_roughness))) {
  return;
 }
 let p=int2(id.xy);
 let d=surface_depth[p];
 var packed=float4(0.,0.,0.,-1.);
 if (d>0.) {
  let opaque=opaque_depth[p];
  let f0=stable_f0[p];
  let lobe=gbuffer_surface_lobe(d,opaque,surface_receivers[p],stable_normal[p],stable_material[p],f0);
  // A receiver is always lit; only an opaque surface records f0's flag.
  let lit=gbuffer_under_receiver(d,opaque) || gbuffer_lit(f0);
  let traced=lit && planar_coverage_place(reflector_coverage,p)==0u;
  packed=float4(lobe.normal,select(traced, lobe.roughness, -1.));
 }
 traced_normal_roughness.Store(p, packed);
}
