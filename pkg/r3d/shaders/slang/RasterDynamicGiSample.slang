// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
GiTransport gi_transport(float3 p,float3 geometry,float3 normal,float4 sky) {
 return gi_transport_sky(p,geometry,normal,sky,gi_sky_active());
}
VolumeLight dynamic_gi_irradiance_sky(float3 p,float3 geometry,float3 normal,float4 sky,float scale,float sky_gate) {
 return gi_receiver(p,normal,scale,sky_gate,gi_transport(p,geometry,normal,sky));
}

// The horizon of the former live baseline (D-188). Even a partially
// sky-lit surface keeps full sun once it clears the horizon.
float grid_sun(float4 field) {
 return smoothstep(0.,.15,1.-field.a);
}
