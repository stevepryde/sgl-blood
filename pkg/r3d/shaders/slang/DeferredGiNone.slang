// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Completion.slang"
// Source completion of a view that defers no dynamic GI sample
// (source_gi.wgsl's counterpart): no pixel is deferred, so nothing calls
// for the light and nothing keeps it.
float4 source_resolved_light(uint2 id,float3 world,float3 base,float3 geometry_normal,float3 v,GBufferMaterial material,float4 aniso,float environment_scale) {
 return float4(0.,0.,0.,1.);
}
void source_deferred_keep(int2 p,float4 light) {}
