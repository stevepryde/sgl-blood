// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "SkyBruneton.slang"
#include "Sky.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "SkyCommon.slang"

// The transmittance table: Bevy 9d120361303727a66b62f31f0d053793af62417a
// crates/bevy_pbr/src/atmosphere/transmittance_lut.wesl (MIT OR Apache-2.0,
// ../../LICENSE-bevy.txt), whose integral (ray_optical_depth) is
// shading/sky.wgsl's: each texel is the air's transmittance from the radius
// and zenith cosine Bruneton's mapping gives it to the top of the atmosphere.
[[vk::binding(4, 0)]] [format("rgba16f")] WTexture2D<float4> transmittance_lut_out;

[shader("compute")]
[numthreads(16,16,1)]
void transmittance_lut_main(uint3 idx : SV_DispatchThreadID) {
 let size=uint2(SKY_TRANSMITTANCE_WIDTH,SKY_TRANSMITTANCE_HEIGHT);
 if (any(idx.xy>=size)) {
  return;
 }
 let uv=(float2(idx.xy)+0.5)/float2(size);
 // Map UV coordinates to view height (r) and zenith cos angle (mu).
 let r_mu=transmittance_lut_uv_to_r_mu(uv);
 // The optical depth from view height r to the top atmosphere boundary.
 let optical_depth=ray_optical_depth(density_scales(),r_mu.x,r_mu.y);
 let transmittance=exp(-optical_depth);
 transmittance_lut_out.Store(idx.xy, float4(transmittance,1.));
}
