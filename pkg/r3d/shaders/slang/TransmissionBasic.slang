// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The transmission provider of the Basic binding tier, which binds no copy
// of the frame: none is held, so a transmissive surface takes the fallback,
// the light behind it blended through unrefracted (transmission.wgsl); nor
// any volume layer, whose passes the Basic tier never creates. A program
// composes it or transmission_extended.wgsl, exactly one.
bool transmission_frame_held() {
 return false;
}
float2 transmission_frame_size() {
 return float2(1.);
}
float4 transmission_frame_sample(float2 uv,float lod,float viewDepth,float2 fragCoord) {
 return float4(0.);
}
// No frame is held, so no surface of one lies in front of a fragment.
float transmission_frame_depth(float2 uv) {
 return SCENE_DEPTH_FAR;
}
float4 receiver_bounce(int2 p) { return float4(-1.); }
// The farthest depth (reversed-Z), behind which a second exit pass, which
// this tier never creates, would keep nothing.
float volume_exit_layer(int2 texel) {
 return 0.;
}
