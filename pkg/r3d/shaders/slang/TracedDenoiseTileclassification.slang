// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/packing.slang>
#ifdef SINGLE_LANE
#include "TracedDenoiseLanesOne.slang"
#else
#include "TracedDenoiseLanesFour.slang"
#endif
#include "FfxDenoiserShadowsUtil.slang"
#include "FfxDenoiserShadowsTileclassification.slang"
#include "ShadowMaskSlots.slang"
#include "TracedShadowsCommon.slang"
#include "TracedDenoiseCommon.slang"

// The ray-traced shadow stage's denoiser, its first pass (the
// architecture's Ray-traced shadows): AMD's tile classification over one
// word's slots (`denoise_word`, the mask's layer), in one invocation, a
// slot a lane of the program's lanes (traced_denoise_lanes_*.wgsl). Group
// 0 is the pass's own, a chain's targets and word.
//
// Ports Wicked Engine 2ff1d9e's rtshadow_denoise_tileclassificationCS.hlsl
// (MIT, ../../LICENSE-wicked.txt): the callbacks AMD's
// ffx_denoiser_shadows_tileclassification.h takes, over the stage's
// targets, under INVERTED_DEPTH_RANGE. Changed at the port boundary: the
// slots in one invocation, a slot a lane of the port's values
// (ffx_denoiser_shadows_tileclassification.wgsl), where Wicked dispatches
// each with its index pushed (rtshadow_denoise_lightindex), so the tile
// masks, metadata and history hold the four slots in one texel's
// channels, a lane's its own, and one lane leaves the others zero; every
// word that holds a light is classified, by a chain of its own targets,
// where Wicked denoises its first four lights and blends the others
// temporally (D-101);
// depth and motion are the G-buffer's at the pixel each tracing pixel
// stands for (traced_texel_pixel; Wicked's reads at did * 2), its normals the trace's
// half-resolution copy, as Wicked's (traced_denoise_common.wgsl), each
// read once a pixel (FFX_DNSR_Shadows_Surface, D-118), where Wicked's
// callbacks each load what they need; the
// previous depth is the stage's own, linear, and the depth a pixel's
// surface is expected to have had there is its own (traced_previous_depth:
// its linear depth plus the G-buffer's depth motion), where Wicked's
// reprojects its current point through the camera alone
// (FFX_DNSR_Shadows_GetReprojectionMatrix), which rejects the moments of a
// surface the camera follows in every frame it travels along its view
// axis by more than about 1% of the surface's depth; a pixel the trace found
// nothing lit at reads as the sky, as the trace records it; AMD's kernel
// weights are constants (ffx_denoiser_shadows_tileclassification.wgsl);
// a slot's first frame is the stage's history restarting or the slot's
// light changing (ShadowMaskSlots.restart), whose previous moments read as
// zero, as Wicked clears its resources on its first frame; the history is
// sampled bilinearly from the scratch's two packed halves a lane
// (traced_denoise_common.wgsl), where Wicked keeps it in R16G16 and
// samples it through a linear sampler; the previous moments are read
// where the history is, their mean and spread by Catmull-Rom and their
// count bilinearly (FFX_DNSR_Shadows_ReadPreviousMomentsBuffer, D-147),
// where Wicked loads the texel the history's point falls in;
// the moments are kept in RGBA16F, a layer a moment (mean, variance and
// temporal sample count) and a slot a channel, a lane its own, where Wicked
// keeps R11G11B10 a light (D-146); and the filter passes run over the
// groups this pass lists alone, those with a lane that is not cleared
// (FFX_DNSR_Shadows_WriteMetadata, #1079), where Wicked's run over every
// group and skip a cleared one in each: a group whose every lane is
// cleared takes here what those passes wrote it, its value in the filtered
// history the next frame reads and in the denoised visibility
// (FFX_DNSR_Shadows_WriteClearedResults).
[[vk::binding(0, 0)]] DepthTexture2D denoise_depth;
// The tracing pixels' packed shading normals and block indices the trace writes.
[[vk::binding(1, 0)]] Texture2D<float4> denoise_normal;
// Every word's tile masks, a layer a word.
[[vk::binding(2, 0)]] Texture2DArray<uint4> denoise_tiles;
[[vk::binding(3, 0)]] Texture2DArray<float4> denoise_moments_previous;
[[vk::binding(4, 0)]] Texture2DArray<uint4> denoise_history;
[[vk::binding(5, 0)]] Texture2D<float4> denoise_previous_depth;
[[vk::binding(6, 0)]] Texture2D<float4> denoise_motion;
[[vk::binding(7, 0)]] ConstantBuffer<TracedParams> traced;
[[vk::binding(8, 0)]] ConstantBuffer<ShadowMaskSlots> shadow_mask_slots;
[[vk::binding(9, 0)]] [format("rgba32ui")] WTexture2D<uint4> denoise_metadata;
[[vk::binding(10, 0)]] [format("r32ui")] WTexture2DArray<uint4> denoise_reprojection;
[[vk::binding(11, 0)]] [format("rgba16f")] WTexture2DArray<float4> denoise_moments;
// The tracing resolution's linear depth this frame, the sky's where the
// G-buffer drew nothing lit.
[[vk::binding(12, 0)]] Texture2D<float4> denoise_half_depth;
// The word of the slot table, the mask's layer, whose slots this chain
// filters.
[[vk::binding(13, 0)]] ConstantBuffer<uint> denoise_word;
[[vk::binding(14, 0)]] SamplerState denoise_linear;
// This frame's filtered history, which the first filter pass writes and
// the next frame's classification reads (binding 4); the denoised
// visibility, which the last writes (traced_denoise_filter.wgsl); and the
// filter passes' tile list and indirect dispatches
// (traced_denoise_common.wgsl).
[[vk::binding(15, 0)]] [format("r32ui")] WTexture2DArray<uint4> denoise_filtered;
[[vk::binding(16, 0)]] RWStructuredBuffer<uint> denoise_output;
[[vk::binding(17, 0)]] RWStructuredBuffer<Atomic<uint>> denoise_filter_tiles;
[[vk::binding(18, 0)]] RWStructuredBuffer<Atomic<uint>> denoise_filter_groups;

// Whether this is each of the word's slots' first frame: the stage's
// history restarted, or the slot's light changed.
FfxDnsrBool FFX_DNSR_Shadows_IsFirstFrame() {
 let restart=((uint4(shadow_mask_slots.restart)>>shadow_mask_layer_slots(denoise_word))&uint4(1u))!=uint4(0u);
 return ffx_dnsr_bool(bool4(traced.frame==0u)|restart);
}
uint2 FFX_DNSR_Shadows_GetBufferDimensions() {
 return uint2(traced.reduced.xy);
}
float2 FFX_DNSR_Shadows_GetInvBufferDimensions() {
 return traced.reduced.zw;
}
// The unit vector from `world_position` back along its pixel's view ray:
// toward the eye where the rays meet there (a projection whose clip w is
// the view depth, TracedParams.depth_motion), and along the camera's axis
// under any other, an orthographic camera's rays being parallel. Its eye
// lies on one of them alone, and in front of the receivers behind its
// plane, which a vector toward it reads as facing away from the view.
float3 FFX_DNSR_Shadows_GetViewDirection(float3 world_position) {
 if (traced.depth_motion==0u) {
  return normalize(float3(traced.view[0].z,traced.view[1].z,traced.view[2].z));
 }
 return normalize(traced.eye.xyz-world_position);
}
// The length AMD's depth tolerance is a share of, for a surface expected at
// linear depth `expected_depth`: the depth's magnitude where the view rays
// meet at the eye, upstream's own rule (a pixel's span there grows with the
// depth, and the depth error with it), and the view's extent under any
// other projection (traced_view_extent), where the depth is the distance
// from the camera's plane and says nothing of a pixel's span: a share of it
// fell to nothing at the plane, so receivers near it restarted whenever the
// camera moved, and grew without bound behind a camera set far back, so a
// surface revealed there kept what covered it (D-136).
float FFX_DNSR_Shadows_GetDepthToleranceScale(float expected_depth) {
 if (traced.depth_motion==0u) {
  return traced_view_extent();
 }
 return abs(expected_depth);
}
float4x4 FFX_DNSR_Shadows_GetViewProjectionInverse() {
 return traced.inverse_view_projection;
}
float2 FFX_DNSR_Shadows_GetJitterDelta() {
 return traced.jitter_delta;
}
float FFX_DNSR_Shadows_ReadPreviousLinearDepth(int2 idx) {
 let last=int2(FFX_DNSR_Shadows_GetBufferDimensions())-1;
 return denoise_previous_depth[clamp(idx,int2(0),last)].x;
}
// The absolute difference between `expected` and the previous frame's linear
// depth at `previous_depth_uv` (the unjittered motion reprojection shifted
// by `traced.jitter_delta` onto the previous frame's jittered depth grid).
// Evaluates the nearest texel (preserving silhouette boundaries against sky
// or background) and, when all four bilinear taps are valid receivers, the
// plane-exact bilinear depth (harmonic in linear depth under perspective,
// where 1/Z is affine in screen UV; linear under orthographic, where Z is
// affine and may be negative), taking the smaller discrepancy.
float FFX_DNSR_Shadows_PreviousDepthDifference(float2 previous_depth_uv,float expected) {
 let dims=float2(FFX_DNSR_Shadows_GetBufferDimensions());
 let pos=previous_depth_uv*dims-.5;
 let base=int2(floor(pos));
 let f=pos-floor(pos);
 if (all(f==float2(0.))) {
  let d00=FFX_DNSR_Shadows_ReadPreviousLinearDepth(base);
  return select(traced_holds_receiver(d00), abs(d00-expected), TRACED_SKY_DEPTH);
 }
 let d00=FFX_DNSR_Shadows_ReadPreviousLinearDepth(base);
 let d10=FFX_DNSR_Shadows_ReadPreviousLinearDepth(base+int2(1,0));
 let d01=FFX_DNSR_Shadows_ReadPreviousLinearDepth(base+int2(0,1));
 let d11=FFX_DNSR_Shadows_ReadPreviousLinearDepth(base+int2(1,1));
 let near_x0=select(f.x>=.5, d10, d00);
 let near_x1=select(f.x>=.5, d11, d01);
 let nearest=select(f.y>=.5, near_x1, near_x0);
 var diff=select(traced_holds_receiver(nearest), abs(nearest-expected), TRACED_SKY_DEPTH);
 if (traced_holds_receiver(d00) && traced_holds_receiver(d10) && traced_holds_receiver(d01) && traced_holds_receiver(d11)) {
  let w00=(1.-f.x)*(1.-f.y);
  let w10=f.x*(1.-f.y);
  let w01=(1.-f.x)*f.y;
  let w11=f.x*f.y;
  if (traced.depth_motion==0u) {
   let interp=w00*d00+w10*d10+w01*d01+w11*d11;
   diff=min(diff,abs(interp-expected));
  } else {
   let min_d=min(min(d00,d10),min(d01,d11));
   let max_d=max(max(d00,d10),max(d01,d11));
   if (min_d>0. && max_d<=min_d*2.) {
    let interp=1./(w00/d00+w10/d10+w01/d01+w11/d11);
    diff=min(diff,abs(interp-expected));
   }
  }
 }
 return diff;
}

// Tracing pixel `did`'s linear depth, the sky's for the sky and unlit pixels, which
// says whether it receives shadows (FFX_DNSR_Shadows_IsShadowReciever) and
// is its surface's (FFX_DNSR_Shadows_ReadSurface): read once, before the
// group's skips, which need no more of a pixel.
float FFX_DNSR_Shadows_ReadReceiverDepth(uint2 did) {
 return traced_denoise_linear_depth(did);
}
bool FFX_DNSR_Shadows_IsShadowReciever(float receiver_depth) {
 return traced_holds_receiver(receiver_depth);
}
// What AMD's callbacks read of a tracing pixel's surface, each texture
// read once (FFX_DNSR_Shadows_ReadSurface), where a callback each loaded
// what it needed: the trace's normals four times, for the normal and
// three times for the pixel they record, its linear depth three, and the
// G-buffer's motion twice.
struct FFX_DNSR_Shadows_Surface {
 // The G-buffer's depth at the full-resolution pixel the tracing pixel
 // stands for (traced_texel_pixel), the sky's (0) where the trace found
 // nothing lit, so that an unlit pixel is no receiver: the reprojection
 // reconstructs its position from it.
 float depth;
 // Its linear depth, the sky's for the sky and unlit pixels.
 float linear_depth;
 // Its shading normal.
 float3 normals;
 // The G-buffer's motion at that full-resolution pixel: the velocity in
 // UV, and the depth motion with its validity (traced_previous_depth).
 float4 motion;
};
// Tracing pixel `did`'s surface, of linear depth `receiver_depth`
// (FFX_DNSR_Shadows_ReadReceiverDepth); past the tracing size, the render
// size's last pixel's.
FFX_DNSR_Shadows_Surface FFX_DNSR_Shadows_ReadSurface(uint2 did,float receiver_depth) {
 let record=traced_denoise_record(did);
 let pixel=traced_texel_pixel(did,record);
 var depth=0.;
 var normal=float3(0.);
 if (traced_holds_receiver(receiver_depth)) {
  normal=traced_denoise_normal(record);
  if (traced.depth_motion==0u) {
   depth=denoise_depth[pixel];
  }
 }
 return FFX_DNSR_Shadows_Surface(depth,receiver_depth,normal,denoise_motion[pixel]);
}
float FFX_DNSR_Shadows_ReadDepth(FFX_DNSR_Shadows_Surface surface) {
 return surface.depth;
}
float3 FFX_DNSR_Shadows_ReadNormals(FFX_DNSR_Shadows_Surface surface) {
 return surface.normals;
}
float2 FFX_DNSR_Shadows_ReadVelocity(FFX_DNSR_Shadows_Surface surface) {
 return surface.motion.xy;
}
// The linear depth `surface`, at `world_position`, had from the last
// submitted frame's view, and whether it had one.
typedef TracedPreviousDepth FFX_DNSR_Shadows_PreviousLinearDepth;
FFX_DNSR_Shadows_PreviousLinearDepth FFX_DNSR_Shadows_GetPreviousLinearDepth(FFX_DNSR_Shadows_Surface surface,float3 world_position) {
 return traced_previous_depth(surface.linear_depth,surface.motion,world_position);
}
// The word's slots' masks of an 8×4 tile, a lane each.
FfxDnsrUint FFX_DNSR_Shadows_ReadRaytracedShadowMask(uint2 tile_index) {
 return ffx_dnsr_uint(denoise_tiles[uint3(tile_index,denoise_word)]);
}
// Each slot's previous moments at `history_uv`, where the history is read,
// zero in its first frame: mean (layer 0) and normalized spread (layer 1,
// `clamp(s / count, 0, 0.25)`) via Jimenez's 5-tap hardware-bilinear
// Catmull-Rom filter (SIGGRAPH 2016; NRD SIGMA `BicubicFilterNoCorners`,
// algebraically equivalent to the cornerless 4x4 Catmull-Rom kernel), and
// sample count (layer 2) via hardware bilinear, taking a 3-load exact fast
// path at integer texel centres (still views and exact integer shifts).
// AMD and Wicked load a single nearest texel, which trails slow sub-pixel
// pans by ~1 px; plain bilinear diffuses moments upwind and puts the shadow
// 0.27–0.38 px ahead (D-147, S-38).
FFX_DNSR_Shadows_Moments FFX_DNSR_Shadows_ReadPreviousMomentsBuffer(float2 history_uv) {
 let dims=float2(FFX_DNSR_Shadows_GetBufferDimensions());
 let pos=history_uv*dims;
 let center=floor(pos-.5)+.5;
 let f=pos-center;
 FfxDnsrFloat mean = {};
 FfxDnsrFloat spread = {};
 FfxDnsrFloat count = {};
 if (all(f==float2(0.))) {
  let q=clamp(int2(center),int2(0),int2(dims)-1);
  mean=ffx_dnsr_float(denoise_moments_previous[uint3(q,0u)]);
  spread=ffx_dnsr_float(denoise_moments_previous[uint3(q,1u)]);
  count=ffx_dnsr_float(denoise_moments_previous[uint3(q,2u)]);
 } else {
  let inv_dims=1./dims;
  let f2=f*f;
  let f3=f2*f;
  let w0=-.5*f3+f2-.5*f;
  let w1=1.5*f3-2.5*f2+1.;
  let w2=-1.5*f3+2.*f2+.5*f;
  let w3=.5*f3-.5*f2;
  let w12=w1+w2;
  let tc0=(center-1.)*inv_dims;
  let tc12=(center+w2/w12)*inv_dims;
  let tc3=(center+2.)*inv_dims;
  let p0=w12.x*w0.y;
  let p1=w0.x*w12.y;
  let p2=w12.x*w12.y;
  let p3=w3.x*w12.y;
  let p4=w12.x*w3.y;
  let inv_total=1./(p0+p1+p2+p3+p4);
  mean=saturate((
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc12.x,tc0.y), 0u), 0.))*p0+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc0.x,tc12.y), 0u), 0.))*p1+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(tc12, 0u), 0.))*p2+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc3.x,tc12.y), 0u), 0.))*p3+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc12.x,tc3.y), 0u), 0.))*p4
  )*inv_total);
  spread=clamp((
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc12.x,tc0.y), 1u), 0.))*p0+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc0.x,tc12.y), 1u), 0.))*p1+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(tc12, 1u), 0.))*p2+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc3.x,tc12.y), 1u), 0.))*p3+
   ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(float2(tc12.x,tc3.y), 1u), 0.))*p4
  )*inv_total,FfxDnsrFloat(0.),FfxDnsrFloat(.25));
  count=ffx_dnsr_float(denoise_moments_previous.SampleLevel(denoise_linear, float3(history_uv, 2u), 0.));
 }
 let first=FFX_DNSR_Shadows_IsFirstFrame();
 return FFX_DNSR_Shadows_Moments(
  select(first, FfxDnsrFloat(0.), mean),
  select(first, FfxDnsrFloat(0.), spread*count),
  select(first, FfxDnsrFloat(0.), count));
}
// The history's means at `texel`, a slot a lane.
FfxDnsrFloat traced_denoise_history(int2 texel) {
 let p=clamp(texel,int2(0),int2(FFX_DNSR_Shadows_GetBufferDimensions())-1);
 var words=uint4(denoise_history[uint3(p,0u)].x,0u,0u,0u);
 if (FFX_DNSR_LANE_COUNT>1u) {
  words.y=denoise_history[uint3(p,1u)].x;
  words.z=denoise_history[uint3(p,2u)].x;
  words.w=denoise_history[uint3(p,3u)].x;
 }
 return ffx_dnsr_unpack_mean(ffx_dnsr_uint(words));
}
// The history's means at `history_uv`, filtered bilinearly and clamped to
// the edge, as Wicked's sampler_linear_clamp filters it, from its four
// texels about it (1-load fast path at exact texel centres).
FfxDnsrFloat FFX_DNSR_Shadows_ReadHistory(float2 history_uv) {
 let dims=float2(FFX_DNSR_Shadows_GetBufferDimensions());
 let position=history_uv*dims-.5;
 let base=int2(floor(position));
 let fraction=position-floor(position);
 if (all(fraction==float2(0.))) {
  return traced_denoise_history(base);
 }
 let top=lerp(traced_denoise_history(base),traced_denoise_history(base+int2(1,0)),fraction.x);
 let bottom=lerp(traced_denoise_history(base+int2(0,1)),traced_denoise_history(base+int2(1,1)),fraction.x);
 return lerp(top,bottom,fraction.y);
}

void FFX_DNSR_Shadows_WriteReprojectionResults(uint2 did,FfxDnsrFloat mean,FfxDnsrFloat variance) {
 let packed=ffx_dnsr_uint_texel(traced_denoise_pack(mean,variance));
 denoise_reprojection.Store(uint3(did,0u), uint4(packed.x,0u,0u,0u));
 if (FFX_DNSR_LANE_COUNT>1u) {
  denoise_reprojection.Store(uint3(did,1u), uint4(packed.y,0u,0u,0u));
  denoise_reprojection.Store(uint3(did,2u), uint4(packed.z,0u,0u,0u));
  denoise_reprojection.Store(uint3(did,3u), uint4(packed.w,0u,0u,0u));
 }
}
// Each slot's moments in its lane's channel of each moment's layer; one
// lane leaves the word's other slots, which then hold no light, zero.
void FFX_DNSR_Shadows_WriteMoments(uint2 did,FfxDnsrFloat m,FfxDnsrFloat s,FfxDnsrFloat count) {
 let spread=select(count<=FfxDnsrFloat(0.), FfxDnsrFloat(0.), clamp(s/count,FfxDnsrFloat(0.),FfxDnsrFloat(.25)));
 denoise_moments.Store(uint3(did,0u), ffx_dnsr_float_texel(m));
 denoise_moments.Store(uint3(did,1u), ffx_dnsr_float_texel(spread));
 denoise_moments.Store(uint3(did,2u), ffx_dnsr_float_texel(count));
}
// A group's metadata, which one of its threads writes, and its entry in
// the filter passes' list unless every lane is cleared: the passes are
// dispatched over the listed groups alone, a row of the dispatch each
// TRACED_FILTER_ROW entries.
void FFX_DNSR_Shadows_WriteMetadata(uint2 gid,FfxDnsrUint mask) {
 denoise_metadata.Store(gid, ffx_dnsr_uint_texel(mask));
 if (ffx_dnsr_all((mask&FfxDnsrUint(TILE_META_DATA_CLEAR_MASK))!=FfxDnsrUint(0u))) {
  return;
 }
 let grid=traced_filter_grid();
 let entry=denoise_filter_tiles[uint(denoise_word)].add(1u);
 if (entry<grid.x*grid.y) {
  denoise_filter_tiles[traced_filter_entries(denoise_word)+entry].store(gid.x|(gid.y<<16u));
  denoise_filter_groups[denoise_word*4u].store(TRACED_FILTER_ROW);
  denoise_filter_groups[denoise_word*4u+1u].max(entry/TRACED_FILTER_ROW+1u);
 }
}
// What the filter passes wrote a pixel of a group whose every lane is
// cleared, of value `mean` (0 or 1) and no variance, which they no longer
// visit: the first, the filtered history, and the last, the denoised
// visibility, as traced_denoise_filter.wgsl writes each. The pass between
// wrote nothing, its target holding the value already
// (FFX_DNSR_Shadows_WriteReprojectionResults).
void FFX_DNSR_Shadows_WriteClearedResults(uint2 did,FfxDnsrFloat mean) {
 let packed=ffx_dnsr_uint_texel(traced_denoise_pack(mean,FfxDnsrFloat(0.)));
 denoise_filtered.Store(uint3(did,0u), uint4(packed.x,0u,0u,0u));
 if (FFX_DNSR_LANE_COUNT>1u) {
  denoise_filtered.Store(uint3(did,1u), uint4(packed.y,0u,0u,0u));
  denoise_filtered.Store(uint3(did,2u), uint4(packed.z,0u,0u,0u));
  denoise_filtered.Store(uint3(did,3u), uint4(packed.w,0u,0u,0u));
 }
 let size=uint2(traced.reduced.xy);
 if (all(did<size)) {
  denoise_output[denoise_word*(size.x*size.y)+did.y*size.x+did.x]=traced_pack(ffx_dnsr_float_texel(mean));
 }
}

[shader("compute")]
[numthreads(64,1,1)]
void traced_denoise_tile_classification(uint3 gid : SV_GroupID,uint group_index : SV_GroupIndex) {
 FFX_DNSR_Shadows_TileClassification(group_index,gid.xy);
}
