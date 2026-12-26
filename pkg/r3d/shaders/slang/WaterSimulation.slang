// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "WaterGrid.slang"

// Adapted from three.js r187 (7e89746, MIT, ../../LICENSE-three.txt),
// examples/webgl_gpgpu_water.html: four-neighbour wave, cosine disturbance
// and height differences. Its half-neighbour-sum minus the older height is
// the undamped fixed Courant²=1/2 case. Factor the Laplacian into face
// gradients and divergence (Arakawa C grid, Arakawa & Lamb 1977) for
// constant-depth linear shallow water. No advection or moving shoreline.
// Apply time-based decay to both height and velocity so damping does not
// introduce a restoring force at zero wave number.
[[vk::binding(1, 0)]] StructuredBuffer<float4> state;
[[vk::binding(2, 0)]] RWStructuredBuffer<float4> result;

// Reflect by substituting the centre height and zero normal flow.
float3 neighbour(uint2 p,float h) {
    if (closed(p)) { return float3(h,0.,0.); }
    return state[index_of(p)].xyz;
}

static const uint2 X = uint2(1,0);
static const uint2 Z = uint2(0,1);

[shader("compute")]
[numthreads(8,8,1)]
void advance(uint3 tid : SV_DispatchThreadID) {
    let p=step_data.start+tid.xy;
    if (any(p>=step_data.end) || closed(p)) { return; }
    let i=index_of(p);
    let cell=state[i].xyz;
    let left=neighbour(p-X,cell.x);
    let back=neighbour(p-Z,cell.x);
    let right=neighbour(p+X,cell.x);
    let front=neighbour(p+Z,cell.x);
    let scale=step_data.dt/step_data.spacing;
    let outgoing=cell.yz-step_data.gravity*scale*(float2(right.x,front.x)-cell.xx);
    let incoming=float2(left.y,back.z)-step_data.gravity*scale*(cell.xx-float2(left.x,back.x));
    let divergence=outgoing-incoming;
    var height=(cell.x-step_data.depth*scale*(divergence.x+divergence.y))*step_data.decay;
    for(var j=0u;j<MAX_IMPULSES;j++) {
        if (j>=step_data.count) { break; }
        let impulse=step_data.impulses[j];
        let distance_m=length((float2(p)+0.5)*step_data.spacing-impulse.xy);
        if (distance_m<impulse.z) {
            height+=0.5*impulse.w*(1.+cos(3.14159265*distance_m/impulse.z));
        }
    }
    result[i]=float4(clamp(height,-step_data.bound,step_data.bound),outgoing*step_data.decay,0.);
}

[shader("compute")]
[numthreads(8,8,1)]
void publish(uint3 tid : SV_DispatchThreadID) {
    let p=step_data.start+tid.xy;
    if (any(p>=step_data.end) || closed(p)) { return; }
    let i=index_of(p);
    let h=state[i].x;
    let minus=float2(neighbour(p-X,h).x,neighbour(p-Z,h).x);
    let plus=float2(neighbour(p+X,h).x,neighbour(p+Z,h).x);
    let slopes=(minus-plus)*(0.5/step_data.spacing);
    var foam=0.;
    if (step_data.foam!=0u) {
        let crest=float2(2.*h)-minus-plus;
        foam=clamp((crest.x+crest.y)/step_data.spacing,0.,1.);
    }
    result[i]=float4(h,slopes,foam);
}
