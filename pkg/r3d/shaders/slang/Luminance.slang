// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Rec. 709 luminance of linear RGB.
float luminance(float3 color) {
 return dot(color,float3(.2126,.7152,.0722));
}
