// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
float2 outline_project(float4 c,float4 d,float2 size,float width,float2 limits) {
 // Beyond these projection ranges leave the vertex unexpanded. With
 // w in (1e-12, 1e12], |NDC| and |d| <= 1e10, and half-size <= 32768,
 // every intermediate under any WGSL reassociation stays below 4e36.
 if (c.w<=1e-12 || c.w>1e12 || any(abs(c.xy)*1e-10>float2(c.w)) ||
    any(abs(d.xyw)>float3(1e10))) {return float2(0.);}
 let half_size=size*0.5;
 let q=half_size*(d.xy-c.xy/c.w*d.w)/c.w;
 let scale=max(abs(q.x),abs(q.y));
 if (scale<=1e-12) {return float2(0.);}
 let unit=q/scale;
 let magnitude=length(unit);
 // Bound each product BEFORE multiplying. Even a minimum pixel
 // clamp can exceed the clip budget. Half-size is at least 0.5,
 // so the final offset is at most 2e30 per component.
 let length_px=scale*magnitude;
 let projected=length_px*min(width,1e30/max(length_px,1.));
 let pixels=min(clamp(projected,limits.x,limits.y),1e30/max(c.w,1.));
 return unit/magnitude*(pixels/half_size)*c.w;
}
float2 outline_add(float2 xy,float2 offset) {
 // Leave headroom for addition even at the largest finite clip input.
 return clamp(xy,float2(-1e37),float2(1e37))+offset;
}
