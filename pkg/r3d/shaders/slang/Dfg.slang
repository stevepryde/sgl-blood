// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The DFG table (lookup_tables.wgsl) at a receiver's N.V and perceptual
// roughness.
float2 surface_dfg(float nv,float rough) {
 return lookup_dfg(lookup_tables,environment_sampler,nv,rough);
}
// The sheen lobe's directional albedo (lookup_sheen_albedo) at a receiver's
// N.V and sheen perceptual roughness.
float surface_sheen_albedo(float nv,float rough) {
 return lookup_sheen_albedo(lookup_tables,environment_sampler,nv,rough);
}
