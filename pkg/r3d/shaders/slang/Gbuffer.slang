// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Background motion is current minus previous unjittered UV, +y down,
// bounded to two screens along its longer axis.
static const float GBUFFER_MOTION_LIMIT=2.;
float2 gbuffer_encode_motion(float4 current_clip,float4 previous_clip) {
 let current=current_clip.xy/current_clip.w*float2(0.5,-0.5);
 // The motion times the previous w, finite as w reaches zero; at or behind
 // the plane only the previous position's direction remains.
 let previous_w=max(previous_clip.w,0.);
 let scaled=current*previous_w-previous_clip.xy*float2(0.5,-0.5);
 let longest=max(abs(scaled.x),abs(scaled.y));
 if (previous_w>0. && longest<=GBUFFER_MOTION_LIMIT*previous_w) {
  // Subtract in the same space. Scaling current back up by w can leave
  // a rounding remainder even when both clip positions are identical.
  return current-previous_clip.xy/previous_w*float2(0.5,-0.5);
 }
 // Directly behind the previous camera no direction remains.
 if (longest==0.) {
  return float2(GBUFFER_MOTION_LIMIT,0.);
 }
 return scaled/longest*GBUFFER_MOTION_LIMIT;
}
