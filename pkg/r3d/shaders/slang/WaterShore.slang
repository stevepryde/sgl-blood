// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "WaterGrid.slang"

// Exact squared Euclidean distance, separable lower envelope as in
// Felzenszwalb & Huttenlocher (2012), doi:10.4086/toc.2012.v008a019.
// One lane owns a line. X holds squared horizontal cost. YZ hold a
// parabola's row and first winning integer. No inter-lane atomics.
[[vk::binding(1, 0)]] RWStructuredBuffer<int4> shore_lines;
[[vk::binding(2, 0)]] [format("r32f")] WTexture2D<float4> shore_metres;
// Mask installation limits the side to WebGPU's baseline dimension.
// Each scan visits one line. Each envelope step pushes or pops a row,
// at most once each. Invalid dimensions leave the texture dry of waves.
static const uint SHORE_SIDE = 8192u;
static const uint ENVELOPE_STEPS = 2u*SHORE_SIDE;

[shader("compute")]
[numthreads(64,1,1)]
void shore_rows(uint3 gid : SV_DispatchThreadID) {
    let n=step_data.side;
    if (gid.x>=n || n>SHORE_SIDE) {return;}
    let base=gid.x*n;
    var distance=int(n);
    for(var x=0u;x<SHORE_SIDE;x++){
        if (x>=n) {break;}
        distance=select(closed(uint2(x,gid.x)), 0, distance+1);
        shore_lines[base+x].x=distance;
    }
    distance=int(n);
    for(var k=0u;k<SHORE_SIDE;k++){
        if (k>=n) {break;}
        let i=base+n-1u-k;
        distance=min(distance+1,shore_lines[i].x);
        shore_lines[i].x=distance*distance;
    }
}

[shader("compute")]
[numthreads(64,1,1)]
void shore_columns(uint3 gid : SV_DispatchThreadID) {
    let n=step_data.side;
    let x=gid.x;
    if (x>=n || n>SHORE_SIDE) {return;}
    var count=0u;
    var row=0u;
    for(var step_index=0u;step_index<ENVELOPE_STEPS;step_index++){
        if (row>=n) {break;}
        let cost=shore_lines[row*n+x].x;
        if (cost>=int(n*n)) {
            row++;
            continue;
        }
        var first=0;
        if (count>0u) {
            let last=shore_lines[(count-1u)*n+x];
            let other=shore_lines[uint(last.y)*n+x].x;
            let y=int(row);
            // First integer no worse than the previous parabola.
            let delta=cost+y*y-other-last.y*last.y;
            let divisor=2*(y-last.y);
            first=(max(0,delta)+divisor-1)/divisor;
            if (first<=last.z) {
                count--;
                continue;
            }
        }
        shore_lines[count*n+x].y=int(row);
        shore_lines[count*n+x].z=first;
        count++;
        row++;
    }
    // Evaluate backwards. Each step emits one cell or discards one
    // parabola. Empty columns use the diagonal as a finite no-shore value.
    var remaining=n;
    for(var step_index=0u;step_index<ENVELOPE_STEPS;step_index++){
        if (remaining==0u) {break;}
        let y=int(remaining-1u);
        var squared=int(2u*n*n);
        if (count>0u) {
            let last=shore_lines[(count-1u)*n+x];
            if (y<last.z) {
                count--;
                continue;
            }
            let dy=y-last.y;
            squared=shore_lines[uint(last.y)*n+x].x+dy*dy;
        }
        shore_metres.Store(int2(int(x),y), float4(sqrt(float(squared))*step_data.spacing));
        remaining--;
    }
}
