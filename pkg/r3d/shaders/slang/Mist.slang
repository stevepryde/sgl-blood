// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "FogParameters.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "BindUnlit.slang"
#ifdef SGL_WET
#include "Pbr.slang"
#include <sgl/color_space.slang>
#include "WaterOptics.slang"
#include "WaterFog.slang"
#else
#include "FrameFog.slang"
#endif
#include "TemporalMasks.slang"
#include "Sprite.slang"
#include "MistNoise.slang"

// The mist: billboards at the scene's mist positions, facing the view as
// sprites do (shading/sprite.wgsl), shaded by drifting noise and fogged
// where they stand.
struct Mist {
 float4 clip : SV_Position;
 float2 uv : TEXCOORD0;
 // Where the billboard's noise starts, in noise cells.
 nointerpolation float2 seed : TEXCOORD1;
};
// A billboard's noise starts a whole number of cells below this on each
// axis, chosen by hashing its place in the scene's mist positions, so each
// shows its own pattern. Few enough cells that the finest octave's
// coordinates (4.3 times the base) stay below 2^11 at rest, where f32
// resolves 2^-13 of a cell.
static const uint MIST_SEED_CELLS=256u;
[shader("vertex")]
Mist mist_vs(uint id : SV_VertexID,float3 center : TEXCOORD0,uint index : TEXCOORD1) {
 let p=sprite_quad_corner(id);
 // In the view's image plane, as a sprite of SpriteFacing::Camera faces it.
 let axes=sprite_axes(view.view,float3(0.));
 Mist o = {};
 o.clip=mul(float4(center+axes.right*p.x*frame.mist_size.x+axes.up*p.y*frame.mist_size.y,1.), view.view_projection);
 o.uv=p+float2(.5);
 // The noise's own hash (mist_noise.wgsl), over the index and two odd constants.
 let h=hash_final(index,0x9e3779b9u,0x85ebca6bu);
 o.seed=float2(float(h%MIST_SEED_CELLS),float((h/MIST_SEED_CELLS)%MIST_SEED_CELLS));
 return o;
}
float2 mist_alpha(Mist i) {
 // The noise, 7 by 3 cells across the billboard, moves with the mist's drift.
 let drift=(i.uv-frame.mist_drift*frame.elapsed_seconds)*float2(7.,3.)+i.seed;
 let noise=noise2(drift)*.325+.325+noise2(drift*2.1)*.125+.125+noise2(drift*4.3)*.05+.05;
 // Nothing from the inscribed circle's edge out: the quad's edges touch it.
 let alpha=(1.-smoothstep(.15,.5,length(i.uv-float2(.5))))*smoothstep(.15,.7,noise)*frame.mist_thin_opacity.w;
 return float2(noise,alpha);
}
float4 mist_color(Mist i) {
 let sampleValue=mist_alpha(i);
 let color=lerp(frame.mist_thin_opacity.xyz,frame.mist_dense_yaw.xyz,sampleValue.x);
 return float4(frame_fog(color,i.clip.xy,fragment_view_depth(view.projection,i.clip)),sampleValue.y);
}
[shader("fragment")]
float4 mist_fs(Mist i) : SV_Target0 {
 return mist_color(i);
}
[shader("fragment")]
void mist_depth_fs(Mist i) {
 if (mist_alpha(i).y<=0.) {discard;}
}
// The temporal masks (view/targets.rs): mist is a translucent material in AMD's FSR sample
// (FidelityFX SDK 1.1.4, MIT, see LICENSE-amd-fidelityfx.txt,
// framework/rendermodules/translucency/shaders/translucencyps.hlsl:168-169 and
// samples/fsrapi/fsrapirendermodule.cpp:100-101): no reactivity, its alpha as
// transparency and composition.
struct MistMasked {
 float4 color : SV_Target0;
 float4 reactive : SV_Target1;
 float composition : SV_Target2;
};
[shader("fragment")]
MistMasked mist_masked_fs(Mist i) {
 let color=mist_color(i);
 return MistMasked(color,temporal_reactive(0.),color.a);
}
