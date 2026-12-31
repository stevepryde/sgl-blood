// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Temporal reprojection for reflections: Wicked Engine's (revision
// 2ff1d9e7b36091d6edf9f823af77e6bc9af20e3b, MIT, see LICENSE-wicked.txt)
// shaders/ssr_temporalCS.hlsl, with uv_to_clipspace, clipspace_to_uv and
// is_saturated from globals.hlsli: dual reprojection by motion and by
// reflection hit (Stachowiak and Uludag, SEED, "Towards Effortless
// Photorealism Through Real-Time Raytracing", DD18), depth disocclusion and a
// 3x3 colour box clamp. World-space rays and Velvet accumulate through it;
// each pass keeps its own inputs, reset and outputs. Modified: translated to
// WGSL; loads outside the grid are clamped where HLSL would read zero; the
// pass keeps its own depth history at its traced size in place of the
// previous frame's depth buffer, and supplies the velocity (SGL3D motion,
// current minus previous, negated into Wicked's); a reflection hit on or
// behind the previous camera's plane reprojects off the screen rather than
// mirrored onto it (temporal_reprojection_uv); the depth history, raw
// device depth, is linearised with the near plane it was written under; the
// bilinear fallback floors its base texel where Wicked's uint2 truncates, so
// within half a texel of the top or left edge the weights land on the edge
// texel; only on-screen candidates may win the history selection; the
// disocclusion test compares the history's depth with the receiver's depth
// from the previous camera, where Wicked's (GetDisocclusion, also at
// 4323a33) and AMD's reflection denoiser (FidelityFX SDK c6efa6b,
// ffx_denoiser_reflections_reproject.h) compare it with this frame's, which
// rejects a static plane the camera approaches. That depth is the
// receiver's depth now plus the G-buffer's depth motion (NRD's
// viewZprev = viewZ + motion.z, as the ambient occlusion's temporal pass
// takes it), which holds the camera's movement and the surface's own, so a
// surface the camera follows keeps its history, as it does in Wicked's; the
// reflection hit reprojects between the two frames' cameras without their
// jitter (TemporalView::reprojection), where Wicked's
// CalculateReprojectionBuffer (also at 4323a33) goes through its camera's
// matrices, which carry each frame's jitter (wiScene_Components.cpp,
// CameraComponent::UpdateCamera), while its velocity
// (visibility_velocityCS.hlsl) removes both frames': history is one pixel
// grid, which the motion addresses without jitter (M-20), so a still view
// reads each pixel's own history through either reprojection (D-115). The
// chosen candidate's colour is the one its luminance was judged by, where
// Wicked's samples it again, and the vicinity search tests the eight
// candidates about the first, which it has already tested.
// Reads `temporal_current`, `temporal_history`, `temporal_depth_history` and
// `linear_sampler`.
static const float TEMPORAL_RESPONSE=.95;
static const float TEMPORAL_SCALE=2.;
static const float DISOCCLUSION_DEPTH_WEIGHT=1.;
static const float DISOCCLUSION_THRESHOLD=.9;
// The pass's camera and traced grid.
struct TemporalView {
 // This frame's clip position to the previous frame's, neither with its
 // frame's jitter (view/reflection_camera.rs, Camera::reprojection).
 float4x4 reprojection;
 // Traced width, height, 1/width, 1/height.
 float4 size;
 // The previous reversed-Z infinite projection's near plane, which wrote
 // the depth history.
 float previous_near;
 // This frame's near plane, which wrote the receiver's depth.
 float near;
 // Previous-minus-current raster jitter in +y-down UV space, aligning the
 // depth disocclusion lookup with the previous frame's jittered depth grid
 // while radiance reprojection stays on the unjittered grid (D-115).
 float2 jitter_delta;
};
bool temporal_saturated(float2 uv) {
 return all(uv==clamp(uv,float2(0.),float2(1.)));
}
// Where the point at `depth` seen at `uv` was on the previous frame's screen.
// A point on or behind the previous camera's plane (clip w <= 0) was not on
// it: dividing by a negative w mirrors it onto the screen (a zero one gives
// no finite position), so it lies a screen off, where temporal_saturated
// rejects it. SGL3D's correction: Wicked's
// ssr_temporalCS (2ff1d9e, and 4323a33) divides unguarded, as AMD's
// reflection denoiser (FidelityFX SDK c6efa6b,
// FFX_DNSR_Reflections_GetHitPositionReprojection through ProjectPosition,
// ffx_denoiser_reflections_reproject.h and _common.h), Bevy 9d12036's motion
// vectors (prepass.wesl, and bevy_solari's virtual reflection points in
// resolve_dlss_rr_textures.wesl), Godot b130438's reflection hits
// (effects/screen_space_reflection.glsl) and Filament ef1a133's
// (surface_light_reflections.fs, ssrReprojection) and TAA history
// (antiAliasing/taa/taa.mat) do; Wicked 4323a33's own velocity
// (visibility_velocityCS.hlsl) keeps only a positive previous w, as
// gbuffer_encode_motion does.
float4 temporal_previous_clip(TemporalView view,float2 uv,float depth) {
 let screen=float2(uv.x*2.-1.,1.-uv.y*2.);
 return mul(float4(screen,depth,1.),view.reprojection);
}
float2 temporal_reprojection_uv(TemporalView view,float2 uv,float depth) {
 let previous=temporal_previous_clip(view,uv,depth);
 if (previous.w<=0.) {
  return float2(-1.);
 }
 return previous.xy/previous.w*float2(.5,-.5)+float2(.5);
}
// Both depths belong to the previous camera: `depth` the receiver's view
// depth from it in metres, `history` the device depth it stored. Comparing
// current-camera depth instead rejects a static plane when the camera moves
// toward it.
float temporal_disocclusion(TemporalView view,float depth,float history) {
 let previous=linear_depth(view.previous_near,history);
 return exp(-abs(previous-depth)/depth*DISOCCLUSION_DEPTH_WEIGHT);
}
float temporal_history_depth_texel(TemporalView view,int2 q) {
 let last=int2(view.size.xy)-int2(1);
 return temporal_depth_history[clamp(q,int2(0),last)].x;
}
// Evaluates depth disocclusion at history UV `uv` by reading the previous
// frame's jittered depth grid at `uv + view.jitter_delta`. When jitter
// changed between frames, reversed-Z device depth is affine in screen UV
// across any perspective plane, so bilinear interpolation over four
// continuous receiver taps (no depth cliff > 2x across one texel) matches a
// sloped plane across sub-texel jitter without shifting the radiance history
// off the unjittered grid (D-115); unjittered frames and silhouette/cliff
// texels use the exact nearest tap.
float temporal_history_disocclusion(TemporalView view,float2 uv,float depth) {
 let depth_uv=uv+view.jitter_delta;
 if (all(view.jitter_delta==float2(0.))) {
  let q=int2(floor(depth_uv*view.size.xy));
  return temporal_disocclusion(view,depth,temporal_history_depth_texel(view,q));
 }
 let pos=depth_uv*view.size.xy-float2(.5);
 let base=int2(floor(pos));
 let f=pos-floor(pos);
 let d00=temporal_history_depth_texel(view,base);
 let d10=temporal_history_depth_texel(view,base+int2(1,0));
 let d01=temporal_history_depth_texel(view,base+int2(0,1));
 let d11=temporal_history_depth_texel(view,base+int2(1,1));
 let near_x0=select(f.x>=.5, d10, d00);
 let near_x1=select(f.x>=.5, d11, d01);
 let nearest=select(f.y>=.5, near_x1, near_x0);
 var weight=temporal_disocclusion(view,depth,nearest);
 let min_d=min(min(d00,d10),min(d01,d11));
 let max_d=max(max(d00,d10),max(d01,d11));
 if (min_d>0. && max_d<=min_d*2.) {
  let interp=lerp(lerp(d00,d10,f.x),lerp(d01,d11,f.x),f.y);
  weight=max(weight,temporal_disocclusion(view,depth,interp));
 }
 return weight;
}
// A history colour, the disocclusion weight where it was read (0 when
// disoccluded) and its UV.
struct TemporalHistory { float4 color; float disocclusion; float2 uv;};
// The history at `previous_uv`, whose colour `sampled` the caller has read
// there.
TemporalHistory temporal_previous_color(TemporalView view,float2 previous_uv,float4 sampled,float depth,bool bounded_search) {
 var uv=previous_uv;
 var color=sampled;
 var disocclusion=temporal_history_disocclusion(view,uv,depth);
 if (disocclusion>DISOCCLUSION_THRESHOLD) {
  return TemporalHistory(color,disocclusion,uv);
 }
 // Find the closest sample in the vicinity if a disocclusion is not certain,
 // offsetting each candidate from the best one so far.
 if (disocclusion<DISOCCLUSION_THRESHOLD) {
  let texel=view.size.zw;
  for(var y=-1;y<=1;y++) {
   for(var x=-1;x<=1;x++) {
    if (x==0 && y==0) {
     continue;
    }
    let candidate=uv+float2(int2(x,y))*texel;
    let q=int2(floor((candidate+view.jitter_delta)*view.size.xy));
    var weight=0.;
    if (bounded_search) {
     weight=temporal_disocclusion(view,depth,temporal_history_depth_texel(view,q));
    } else {
     weight=temporal_history_disocclusion(view,candidate,depth);
    }
    if (weight>disocclusion) {
     disocclusion=weight;
     uv=candidate;
    }
   }
  }
  color=temporal_history.SampleLevel(linear_sampler, uv, 0.);
 }
 if (bounded_search && disocclusion<.5) {
  return TemporalHistory(color,0.,uv);
 }
 // Bilinear interpolation on fallback, near edges.
 if (disocclusion<DISOCCLUSION_THRESHOLD) {
  let f=frac(uv*view.size.xy+float2(.5));
  float weights[4] = {(1.-f.x)*(1.-f.y),f.x*(1.-f.y),(1.-f.x)*f.y,f.x*f.y};
  let base=int2(floor(view.size.xy*uv-float2(.5)));
  int2 offsets[4] = {int2(0,0),int2(1,0),int2(0,1),int2(1,1)};
  var color_sum=float4(0.);
  var depth_sum=0.;
  var weight_sum=0.;
  for(var i=0;i<4;i++) {
   let q=clamp(base+offsets[i],int2(0),int2(view.size.xy)-int2(1));
   color_sum+=weights[i]*temporal_history[q];
   depth_sum+=weights[i]*temporal_depth_history[q].x;
   weight_sum+=weights[i];
  }
  color=color_sum/max(weight_sum,.00001);
  disocclusion=temporal_disocclusion(view,depth,depth_sum/max(weight_sum,.00001));
 }
 if (disocclusion<DISOCCLUSION_THRESHOLD) {
  disocclusion=0.;
 }
 return TemporalHistory(color,disocclusion,uv);
}
// Select and clamp history in the encoded colour space. The caller
// blends it with the current sample after decoding to linear radiance.
TemporalHistory temporal_accumulate(TemporalView view,int2 p,float4 current,float4 motion,float reprojection_depth,float depth) {
 // Welford's online algorithm over the 3x3 neighbourhood.
 var m1=float4(0.);
 var m2=float4(0.);
 for(var x=-1;x<=1;x++) {
  for(var y=-1;y<=1;y++) {
   let q=clamp(p+int2(x,y),int2(0),int2(view.size.xy)-int2(1));
   let sampleValue=temporal_current[q];
   m1+=sampleValue;
   m2+=sampleValue*sampleValue;
  }
 }
 let mean=m1/9.;
 let stddev=sqrt(max(m2/9.-mean*mean,float4(0.)));
 // Secondary reprojection based on ray lengths (SEED DD18, slide 45).
 let uv=(float2(p)+.5)*view.size.zw;
 // The receiver's view depth from the previous camera: its depth now and
 // the depth motion its geometry rasterized. Reprojecting its current point
 // through the previous camera instead holds only for a surface at rest:
 // one the camera follows keeps its depth while that point recedes by the
 // camera's travel, and fails the test below once a frame's travel exceeds
 // a tenth of its depth. A surface on or behind the previous camera
 // (no valid depth motion) or nearer than its near plane supplied no
 // history.
 let previous_depth=linear_depth(view.near,depth)+motion.z;
 if (motion.w<=0. || previous_depth<=view.previous_near) {
  return TemporalHistory(current,0.,float2(-1.));
 }
 // SGL3D motion (current minus previous), negated into Wicked's velocity.
 let by_velocity=uv-motion.xy;
 let by_hit=temporal_reprojection_uv(view,uv,reprojection_depth);
 let velocity_inside=temporal_saturated(by_velocity);
 let hit_inside=temporal_saturated(by_hit);
 if (!velocity_inside && !hit_inside) {
  return TemporalHistory(current,0.,float2(-1.));
 }
 let color_velocity=temporal_history.SampleLevel(linear_sampler, by_velocity, 0.);
 let color_hit=temporal_history.SampleLevel(linear_sampler, by_hit, 0.);
 let distance_velocity=abs(luminance(color_velocity.rgb)-luminance(current.rgb));
 let distance_hit=abs(luminance(color_hit.rgb)-luminance(current.rgb));
 // A clamp-to-edge colour outside the viewport is no history candidate,
 // even when its luminance fits better (as Crystal's DFX-57 selection).
 let static_uv=temporal_reprojection_uv(view,uv,depth);
 let static_diff=length((by_velocity-static_uv)*view.size.xy);
 let hit_diff=length((by_velocity-by_hit)*view.size.xy);
 let static_parallax=hit_inside && abs(reprojection_depth-depth)>1e-5*depth && static_diff<.5 && hit_diff>1.;
 let use_velocity=!hit_inside || (!static_parallax && velocity_inside && distance_velocity<distance_hit);
 let previous=temporal_previous_color(view,select(use_velocity, by_velocity, by_hit),select(use_velocity, color_velocity, color_hit),previous_depth,true);
 // Intersect the segment from mean to history with the variance box so
 // Karis-encoded RGB and confidence stay inside luminance(rgb) + a <= 1.
 let extent=TEMPORAL_SCALE*stddev;
 let delta=previous.color-mean;
 let ratio=select(abs(delta)>extent,extent/max(abs(delta),float4(1e-20)),float4(1.));
 let clip_t=min(min(ratio.x,ratio.y),min(ratio.z,ratio.w));
 let history=mean+delta*clip_t;
 return TemporalHistory(history,previous.disocclusion,previous.uv);
}
