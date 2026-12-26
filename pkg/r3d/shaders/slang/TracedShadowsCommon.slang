// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "RoundEven.slang"
// Shared by the ray-traced shadow stage's passes (stages/shadows/traced.rs):
// its parameters, the camera's reconstruction from the G-buffer's depth,
// and Wicked Engine 2ff1d9e's 8-bit packing of a slot's visibility, four
// slots a word of an RGBA32Uint texel (screenspaceshadowCS.hlsl 298–301,
// rtshadow_denoise_temporalCS.hlsl load_shadow and store_shadow; MIT,
// ../../LICENSE-wicked.txt). Changed: a visibility packs rounded to the
// nearest step, where Wicked's truncates, so the denoised visibility the
// mask takes is not biased down by up to a step.
struct TracedParams {
 // The camera's view-projection as it rasterized the G-buffer (jittered),
 // inverted, and its view; and the last submitted frame's view in this
 // frame's render frame (this frame's after a restart).
 float4x4 inverse_view_projection;
 float4x4 view;
 float4x4 previous_view;
 // The full (render) and the tracing resolutions: width, height,
 // 1/width, 1/height.
 float4 full;
 float4 reduced;
 // The camera's position in xyz.
 float4 eye;
 // Fast linear depth unpack: `(z * x + y) / (z * z + w)` whenever `z != 0 || w != 0`
 // (every non-oblique perspective or orthographic projection), else fallback to
 // `traced_linear_depth(traced_position(uv, z))`.
 float4 depth_unpack;
 // Frames since the stage's history restarted; 0 restarts every slot.
 uint frame;
 // Turns the rays' draws on the lights from frame to frame.
 uint seed;
 // 1 where the projection's clip w is the view depth (a perspective
 // projection), so the G-buffer's depth motion is a receiver's change of
 // linear depth, the view rays meet at the eye and a pixel's span grows
 // with the depth; 0 where it carries none (an orthographic projection,
 // whose depth motion is 0, whose view rays run along the camera's axis
 // and whose pixels span the same length at every depth).
 uint depth_motion;
 // The layer of the depth pair (traced.rs `Targets::depth`) this frame
 // writes; the other holds the last frame's.
 uint current;
 // Previous-minus-current raster jitter in +y-down UV space, aligning the
 // disocclusion depth read with the previous frame's jittered depth grid.
 float2 jitter_delta;
 // Precomputed 2D Sobol (0, 2) temporal shift for `seed` (CPU-computed once per frame).
 uint2 sobol;
 // Bitmask of slots holding a light (bits 0..15).
 uint active_slots;
 // Bitmask of words (layers 0..3) holding at least one light.
 uint active_words;
 // Index of the directional light with DIRECTIONAL_LIGHT_SHADOW, or 2 for none.
 uint directional_light;
 uint padding;
};
// The linear depth a texel the G-buffer drew nothing at records, which no
// receiver holds under any projection. A receiver's linear depth says
// nothing else about it: it is negative between an orthographic camera and
// a near plane behind it, and 0 on that camera's plane.
static const float TRACED_SKY_DEPTH=1e30;
// Whether a tracing texel of linear depth `depth` holds a receiver: not the
// sky, nor a pixel the G-buffer drew nothing lit at, which the trace
// records as the sky (traced_pixel). The passes after weigh no other
// texel's visibility.
bool traced_holds_receiver(float depth) {
 return depth<TRACED_SKY_DEPTH;
}
// Wicked's upsample threshold: the weight lost per metre of linear depth
// between a tracing texel and a pixel, and the least weight; how close
// texel depth `a` is to `b`. A texel above the least weight is the pixel's
// surface, to the trace's choice of a block's pixel and to the upsample.
static const float TRACED_DEPTH_FALLOFF=2.;
static const float TRACED_LEAST_WEIGHT=.001;
float traced_closeness(float a,float b) {
 return max(TRACED_LEAST_WEIGHT,1.-saturate(abs(a-b)*TRACED_DEPTH_FALLOFF));
}
// The pixels of a tracing texel's 2×2 block, by index: x, then y.

// Pixel `index` (x, then y) of tracing texel `q`'s 2×2 block, within the
// render size.
uint2 traced_block_pixel(uint2 q,uint index) {
 return min(q*2u+uint2(index&1u,index>>1u),uint2(traced.full.xy)-1u);
}
// The full-resolution pixel tracing texel `q` stands for, whose depth,
// normals and motion every pass takes for it: the pixel of its block whose
// surface it holds (traced_trace.wgsl traced_block_choice), pixel 2q but
// where that holds no receiver or the block holds a feature in front that
// the even pixels miss, whose index in the block the trace records in the
// fourth component of the texel's half-resolution normal, `record`. Its
// rays leave each pixel of that surface in its block in turn
// (traced_block_turn), the pixel it stands for in a restart's frame.
uint2 traced_texel_pixel(uint2 q,float4 record) {
 return traced_block_pixel(q,uint(round_even(record.w)));
}
// Wicked's globals.hlsli reconstruct_position: the world position of the
// G-buffer's device depth `z` at full-resolution `uv`.
float3 traced_position(float2 uv,float z) {
 let h=mul(float4(uv.x*2.-1.,(1.-uv.y)*2.-1.,z,1.),traced.inverse_view_projection);
 return h.xyz/h.w;
}
// Metres along the camera's view axis to `position`, whatever its
// projection.
float traced_linear_depth(float3 position) {
 return -(mul(float4(position,1.),traced.view)).z;
}
// Metres along the camera's view axis for G-buffer device depth `z` at
// full-resolution `pixel`: uses the exact 3-instruction projection unpack
// for every non-oblique perspective or orthographic camera, falling back
// to full matrix unprojection otherwise.
float traced_depth_to_linear(uint2 pixel,float z) {
 let du=traced.depth_unpack;
 if (du.z!=0. || du.w!=0.) {
  return (z*du.x+du.y)/(z*du.z+du.w);
 }
 return traced_linear_depth(traced_position((float2(pixel)+.5)*traced.full.zw,z));
}
// The view's extent under a projection whose view rays are parallel
// (TracedParams.depth_motion 0, orthographic): the smaller of its width and
// height in metres, the same at every depth, which NRD takes for such a
// view's frustum size where it takes the frustum's at a pixel's depth under
// a perspective one (NVIDIA-RTX/NRD 5a28bc7 Shaders/Common.hlsli
// GetFrustumSize, with Source/Sigma.cpp's gMinRectDimMulUnproject; read for
// the practice, none of its code is here). Clip x and y each run 2 across
// the view, and the inverse view-projection's first two columns are what a
// step of 1 in each moves a point in the world.
float traced_view_extent() {
 return 2.*min(length(traced.inverse_view_projection[0].xyz),length(traced.inverse_view_projection[1].xyz));
}
// The linear depth a receiver had from the last submitted frame's view,
// and whether it had one: no value of the depth says it had none, a
// receiver's being of either sign (TRACED_SKY_DEPTH).
struct TracedPreviousDepth {
 float depth;
 bool known;
};
// The linear depth that the receiver of linear depth `depth` at world
// `position` had from the last submitted frame's view, which the
// denoiser's tile classification compares with the stage's own last-frame
// depth where its history lies: its depth now plus the G-buffer's depth motion `motion`
// (gbuffer.wgsl; NRD's viewZprev = viewZ + motion.z), which holds the
// camera's travel and the surface's own, so a surface the camera follows
// keeps its history as a still one does, as ambient occlusion's temporal
// pass and the reflections take it; none, no history, where that depth
// motion is invalid (on or behind the previous camera). Under a projection
// whose clip w is no view depth (TracedParams.depth_motion 0,
// orthographic), the camera's reprojection of `position`, right for still
// surfaces alone, which every receiver has, behind the previous camera's
// plane as in front of it.
TracedPreviousDepth traced_previous_depth(float depth,float4 motion,float3 position) {
 if (traced.depth_motion==0u) {
  return TracedPreviousDepth(-(mul(float4(position,1.),traced.previous_view)).z,true);
 }
 return TracedPreviousDepth(depth+motion.z,motion.w>0.);
}
// A word's four slots' visibility: word w holds the slots of the mask's
// layer w (shadow_mask_layer_slots), channel i's in bits 8i to 8i + 7, so
// the passes read and write a word's four slots together, as the layer
// holds them in its channels: the trace's hits, and the denoised
// visibility the denoiser's last pass writes and the upsample reads.
static const uint4 TRACED_CHANNEL_SHIFTS=uint4(0u,8u,16u,24u);
float4 traced_unpack(uint word) {
 return float4((uint4(word)>>TRACED_CHANNEL_SHIFTS)&uint4(0xffu))/255.;
}
uint traced_pack(float4 visibility) {
 let bytes=uint4(round_even(saturate(visibility)*255.))<<TRACED_CHANNEL_SHIFTS;
 return bytes.x|bytes.y|bytes.z|bytes.w;
}

// The pixels of a tracing texel's 2×2 block, by index: x, then y.
static const uint TRACED_BLOCK_PIXELS=4u;
