// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Copy fields explicitly. A uniform-space pointer cannot be a WGSL function argument.
FogLayout fogParameters() {
 return FogLayout(frame.fog.inverse_length, frame.fog.aerial_reach, frame.fog.fog_slices, frame.fog.aerial_slices);
}
