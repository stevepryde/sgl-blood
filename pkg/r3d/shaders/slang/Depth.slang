// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Linear view depth in metres of a device depth `z` under `perspective`'s
// infinite reversed-Z projection with near plane `near`: very far where
// nothing was drawn (depth 0). The mapping is its own inverse.
float linear_depth(float near,float z) {
 return near/max(z,1e-30);
}
