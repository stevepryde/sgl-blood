// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
VolumeLight dynamic_gi_irradiance_sky(float3 p,float3 geometry,float3 normal,float4 sky,float scale,float sky_gate,bool need_sky) {
 return gi_receiver(p,normal,scale,sky_gate,gi_transport_sky(p,geometry,normal,sky,need_sky));
}

// The horizon of the former live baseline (D-188). Even a partially
// sky-lit surface keeps full sun once it clears the horizon.
float grid_sun(float4 field) {
 return smoothstep(0.,.15,1.-field.a);
}
