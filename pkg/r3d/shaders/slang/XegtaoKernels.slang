// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// XeGTAO, Copyright (C) 2016-2021 Intel Corporation, SPDX-License-Identifier: MIT.
// XeGTAO's pure kernels, one owner for each (XeGTAO.hlsli a5b1686): the Hilbert
// R2 noise of SpatioTemporalNoise, where a slice's samples sit,
// XeGTAO_DepthMIPFilter's weights, XeGTAO_FastACos, XeGTAO_CalculateEdges and
// XeGTAO_PackEdges, and XeGTAO_Denoise's edge weights. Binds nothing.

// The R2 sequence at a cell's Hilbert index (hilbert_lut) in the frame
// `frame`, turned by 288 a frame over 64 frames.
float2 xegtao_noise(uint hilbert_index,uint frame) {
    let index=hilbert_index+288u*(frame%64u);
    return frac(float2(0.5)+float(index)*float2(0.75487766624669276005,0.5698402909980532659114));
}
// XeGTAO's pixelTooCloseThreshold (XeGTAO.hlsli 335): every sample lies at
// least this many pixels from its receiver, so none reads the receiver's
// own pixel, which tells it nothing.
static const float XEGTAO_PIXEL_TOO_CLOSE= 1.3;
// Where sample `step` of a slice's `steps` a side lies, as a share of the
// projected radius `radius_pixels`: (step + noise) / steps, `noise` in
// [0, 1), raised to `power`, then XeGTAO's pixel floor added, so the last
// sample reaches the radius (XeGTAO.hlsli 420 to 433: s = pow((step +
// stepNoise) / stepsPerSlice, sampleDistributionPower) + minS, minS =
// pixelTooCloseThreshold / screenspaceRadius; Bevy 9d12036 ssao.wesl 180
// and 181 square it the same way). A `noise` shared by a slice's steps keeps
// its samples in order outward.

// XeGTAO_DepthMIPFilter's weights (XeGTAO.hlsli 579 to 601) of the four
// depths `d` a coarser texel is made of, `farthest` the largest of them, for
// a search of `effect_radius` metres: 1 within the radius' falloff of the
// farthest and 0 a radius nearer, so a texel leans to its farthest surface
// and something small in front does not swell (depthRangeScaleFactor 0.75,
// XeGTAO.h's default RadiusMultiplier 1.457 and FalloffRange 0.615).
float4 xegtao_depth_filter_weights(float4 d,float farthest,float effect_radius) {
    let radius=0.75*effect_radius*1.457;
    let range=0.615*radius;
    return clamp((float4(farthest)-d)*(-1.0/range)+float4(radius*(1.0-0.615)/range+1.0),float4(0.0),float4(1.0));
}
// A pixel's edges toward its left, right, top and bottom neighbours from its
// view depth `z` and theirs, 1 where the surface continues and 0 across a
// discontinuity, its slope allowed for.
float4 xegtao_edges(float z,float4 neighbours) {
    var edges=neighbours-float4(z);
    let slopes=float2(edges.y-edges.x,edges.w-edges.z)*0.5;
    edges=min(abs(edges),abs(edges+float4(slopes.x,-slopes.x,slopes.y,-slopes.y)));
    return clamp(float4(1.25)-edges/(z*0.011),float4(0.0),float4(1.0));
}
// Edges two bits each, left in the highest, as XeGTAO's R8 edges.
uint xegtao_pack_edges(float4 edges) {
    return uint(dot(round(edges*2.9),float4(64.0,16.0,4.0,1.0)));
}
float4 xegtao_unpack_edges(uint packed) {
    return float4((uint4(packed)>>uint4(6u,4u,2u,0u))&uint4(3u))/3.0;
}
// XeGTAO_Denoise's weights of a pixel's cardinal neighbours (left, right,
// top, bottom) and corners (top-left, top-right, bottom-left, bottom-right)
// from its edges and theirs; the pixel itself weighs 1.2.
struct XeGtaoDenoiseWeights {
    float4 cardinal;
    float4 corners;
};
XeGtaoDenoiseWeights xegtao_denoise_weights(float4 center,float4 left,float4 right,float4 top,float4 bottom) {
    var edges=center*float4(left.y,right.x,top.w,bottom.z);
    let edginess=clamp(1.5-dot(edges,float4(1.0)),0.0,1.0)/1.5*0.5;
    edges=clamp(edges+select(any(center>float4(0.0)), edginess, 0.0),float4(0.0),float4(1.0));
    let corners=0.425*float4(edges.x*left.z+edges.z*top.x,edges.z*top.y+edges.y*right.z,edges.w*bottom.x+edges.x*left.w,edges.y*right.w+edges.w*bottom.y);
    return XeGtaoDenoiseWeights(edges,corners);
}
