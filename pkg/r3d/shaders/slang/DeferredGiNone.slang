// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Completion.slang"
// Source completion of a view that defers no dynamic GI sample
// (source_gi.wgsl's counterpart): no pixel is deferred, so nothing calls
// for the light and nothing keeps it.
ResolvedGi source_resolved_light(uint2 id,float3 world,float3 base,float3 geometry_normal,float3 v,GBufferMaterial material,float4 aniso,float environment_scale) {
 return ResolvedGi(float4(0.,0.,0.,1.),float3(0.));
}
float3 source_inline_specular(float3 world,float3 base,float3 geometry_normal,float3 v,GBufferMaterial material,float4 aniso,float sky_visibility) {
 return float3(0.);
}
void source_deferred_keep(int2 p,float4 light) {}
