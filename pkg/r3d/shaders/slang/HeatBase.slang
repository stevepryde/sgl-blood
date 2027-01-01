// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
// Sousa, GPU Gems 2 §19.1 snapshot/offset; §19.2 rejection with opaque depth
// replacing the alpha mask. Every contributing bilinear tap is checked.
// The snapshot (`source`) holds this frame's colour wherever a fragment
// reads it, its own pixel and its taps, and nothing current beyond: the
// pass copies what the heat can reach and the scissor keeps its fragments
// there (stages/transparent/heat.rs, `reach`).
// Bilinear interpolation has two taps per axis, four total across these nested loops (AR-12).
static const int HEAT_TAPS_PER_AXIS=2;
struct View {
 float4x4 camera;
 // Third row of the view matrix: axial depth is -dot(view_z, vec4(position, 1.)),
 // exact for both perspective and orthographic projections.
 float4 view_z;
 // Render pixels per scene pixel on each axis: displacement is authored in
 // scene pixels and this pass runs at the render size (below it under FSR).
 float2 render_per_scene;
};
[[vk::binding(0, 0)]] ConstantBuffer<View> view;
[[vk::binding(1, 0)]] Texture2D<float4> source;
[[vk::binding(2, 0)]] DepthTexture2D depth;
struct Vertex {
 float4 p : SV_Position;
 float2 displacement : TEXCOORD0;
 float weight : TEXCOORD1;
 float view_depth : TEXCOORD2;
};
[shader("vertex")]
Vertex vs(float3 position : TEXCOORD0, float2 displacement : TEXCOORD1, float weight : TEXCOORD2) {
 let world=float4(position,1.);
 return Vertex(mul(world,view.camera),displacement*view.render_per_scene,weight,-dot(view.view_z,world));
}
// Where the heat lies in front of the opaque depth (and any totally reflecting
// water interface), at weight above 0.
bool covers(Vertex v) {
 let pixel=int2(v.p.xy);
 return v.weight>0. && depth[pixel]<=v.p.z && heat_water_allows(pixel,v.view_depth);
}
// Where it does not cover or displaces nothing, a fragment writes nothing,
// so an earlier triangle's warp of the pixel stands: the pass does not blend,
// and the snapshot's unwarped colour would replace it.
float4 heat(Vertex v) {
 let pixel=int2(v.p.xy);
 let original=source[pixel];
 if (!covers(v) || all(v.displacement==float2(0.))) {
  discard;
 }
 let sample_pixel=v.p.xy+v.displacement*v.weight-float2(.5);
 let base=int2(floor(sample_pixel));
 let f=frac(sample_pixel);
 let size=int2(textureDimensions(source));
 var color=float4(0.);
 for(var y=0;y<HEAT_TAPS_PER_AXIS;y++) {
  for(var x=0;x<HEAT_TAPS_PER_AXIS;x++) {
   let weight=select(x==1, f.x, 1.-f.x)*select(y==1, f.y, 1.-f.y);
   if (weight>0.) {
    let tap=base+int2(x,y);
    // Reject offscreen footprints; never clamp unrelated viewport-edge colors.
    if (any(tap<int2(0)) || any(tap>=size)) {
     return original;
    }
    if (depth[tap]>v.p.z || !heat_water_tap_allows(pixel,tap,v.view_depth)) {
     return original;
    }
    color+=source[tap]*weight;
   }
  }
 }
 return color;
}
[shader("fragment")]
float4 fs(Vertex v) : SV_Target0 {
 return heat(v);
}
// The temporal masks (view/targets.rs): the shimmer changes what a pixel shows while its
// motion follows the still surface behind, the case AMD's FSR documentation
// gives the transparency and composition mask, not reactivity
// (super-resolution-upscaler.md 131; FidelityFX SDK 1.1.4,
// MIT, see LICENSE-amd-fidelityfx.txt): its weight as transparency and
// composition where it covers. It marks no reactivity, so the pass does not
// attach that mask.
struct HeatMasked {
 float4 color : SV_Target0;
 float composition : SV_Target1;
};
[shader("fragment")]
HeatMasked fs_masked(Vertex v) {
 return HeatMasked(heat(v),v.weight);
}
