// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
// Auto exposure, metered at the render size before antialiasing, since FSR
// reads the result (stages/exposure.rs). Ports Bevy 9d12036
// crates/bevy_post_process/src/auto_exposure/auto_exposure.wesl
// (color_to_bin, metering_weight, compute_histogram, compute_average), MIT OR
// Apache-2.0 (../../LICENSE-bevy.txt). Changes: luminance is the shared Rec. 709
// `luminance` of the frame after the authored stops (Bevy's camera exposure);
// the near-black bin positions the percentile window but is excluded from
// the average (Wicked Engine's luminancePass2CS.hlsl; D-46); a NaN luminance
// counts in that bin (Bevy's comparison passes it on to `log2`); the average
// takes each of the 62 in-range bins at its midpoint and the top bin at the
// range's top (Bevy divides bin indices by 63, compressing the average toward
// mid-range by up to an eighth of a stop at the ends); only the first 64
// invocations add a workgroup's nonzero bins to the histogram (Bevy indexes
// its 64 bins with all 256); the compensation curve is linear between
// authored points instead of a 256-texel lookup; a history reset sets the
// correction to its target; the adaptation step stops at the remaining
// delta, so a long frame lands on the target where Bevy and Godot overshoot;
// the result is also written as the frame's exposure multiplier, which the
// tone map and FSR read.
// The most points a compensation curve has (CompensationCurve::MAX_POINTS).
static const uint EXPOSURE_COMPENSATION_POINTS=8u;
// Exactly the histogram's 64 bins; no data can extend either histogram walk.
static const uint EXPOSURE_HISTOGRAM_BINS=64u;
// Compile-time tile steps and workgroup histogram bank count (AR-12): each
// 16x16 workgroup covers a 64x64 pixel tile with 8 banked shared histograms
// (512 u32 atomics = 2,048 B) to eliminate LDS atomic contention.
static const uint HISTOGRAM_TILE_STEPS=4u;
static const uint HISTOGRAM_BANKS=8u;
struct AutoExposure {
 float min_log_lum;
 float inv_log_lum_range;
 float log_lum_range;
 float low_percent;
 float high_percent;
 float speed_up;
 float speed_down;
 float exponential_transition_distance;
 float correction_min;
 float correction_max;
 // Bevy's `globals.delta_time`: the frame's seconds.
 float delta_time;
 // `Exposure::stops`, applied before metering and added to the correction.
 float stops;
 // Nonzero when history restarts: the correction takes its target.
 uint reset;
 uint compensation_points;
 // exp2(stops) and exp2(min_log_lum): the two powers every metered pixel
 // took, once a frame (AutoExposureUniform::new, D-175).
 float stops_scale;
 float min_lum;
 // The compensation curve's points, two per vector: log2 luminance, stops.
 float4 compensation[EXPOSURE_COMPENSATION_POINTS/2u];
};
[[vk::binding(0, 0)]] ConstantBuffer<AutoExposure> settings;
[[vk::binding(1, 0)]] Texture2D<float4> tex_color;
[[vk::binding(2, 0)]] Texture2D<float4> tex_mask;
[[vk::binding(3, 0)]] RWStructuredBuffer<Atomic<uint>> histogram;
// Bevy's `exposure`: the adapted correction in stops.
[[vk::binding(4, 0)]] RWStructuredBuffer<float> correction;
// The frame's exposure multiplier.
[[vk::binding(5, 0)]] [format("r32f")] WTexture2D<float4> exposure;
groupshared Atomic<uint> histogram_shared[512];
// The histogram bin of a colour.
uint color_to_bin(float3 hdr) {
 let lum=luminance(hdr)*settings.stops_scale;
 // Negated, so a NaN luminance also takes the near-black bin.
 if (!(lum>=settings.min_lum)) {
  return 0u;
 }
 // Log2 luminance in [0, 1] over the histogram's range.
 let log_lum=saturate((log2(lum)-settings.min_log_lum)*settings.inv_log_lum_range);
 // Bins 1 to 63; the epsilon check above takes bin 0.
 return uint(log_lum*62.+1.);
}
// The metering mask's weight at `coords`, in 16 levels: at most
// 2^32 / 16 = 16384^2 weighted pixels sum without overflow.
uint metering_weight(float2 coords) {
 let pos=int2(coords*float2(textureDimensions(tex_mask)));
 let mask=tex_mask[pos].r;
 return uint(mask*16.);
}
[shader("compute")]
[numthreads(16,16,1)]
void compute_histogram(
 uint3 workgroup_id : SV_GroupID,
 uint3 local_invocation_id : SV_GroupThreadID,
 uint local_invocation_index : SV_GroupIndex) {
 histogram_shared[local_invocation_index].store(0u);
 histogram_shared[local_invocation_index+256u].store(0u);
 GroupMemoryBarrierWithGroupSync();
 let base=workgroup_id.xy*64u+local_invocation_id.xy;
 let dim=textureDimensions(tex_color);
 let dim_f=float2(dim);
 let bank_offset=(local_invocation_index&7u)*EXPOSURE_HISTOGRAM_BINS;
 var run_bin=0u;
 var run_weight=0u;
 for(var dy=0u;dy<HISTOGRAM_TILE_STEPS;dy++) {
  let coord_y=base.y+dy*16u;
  if (coord_y<dim.y) {
   let v=float(coord_y)/dim_f.y;
   for(var dx=0u;dx<HISTOGRAM_TILE_STEPS;dx++) {
    let coord_x=base.x+dx*16u;
    if (coord_x<dim.x) {
     let weight=metering_weight(float2(float(coord_x)/dim_f.x,v));
     if (weight>0u) {
      let col=tex_color[int2(int(coord_x),int(coord_y))].rgb;
      let bin=color_to_bin(col);
      if (run_weight==0u) {
       run_bin=bin;
       run_weight=weight;
      } else if (bin==run_bin) {
       run_weight+=weight;
      } else {
       histogram_shared[bank_offset+run_bin].add(run_weight);
       run_bin=bin;
       run_weight=weight;
      }
     }
    }
   }
  }
 }
 flush_run(local_invocation_index,bank_offset,run_bin,run_weight);
 GroupMemoryBarrierWithGroupSync();
 // The global histogram is cleared by compute_average.
 if (local_invocation_index<EXPOSURE_HISTOGRAM_BINS) {
  var total=0u;
  for(var bank=0u;bank<HISTOGRAM_BANKS;bank++) {
   total+=histogram_shared[bank*EXPOSURE_HISTOGRAM_BINS+local_invocation_index].load();
  }
  if (total>0u) {
   histogram[local_invocation_index].add(total);
  }
 }
}
// Point `index` of the compensation curve.
float2 compensation_point(uint index) {
 let pair=settings.compensation[index/2u];
 return select(index%2u==1u, pair.zw, pair.xy);
}
// The compensation in stops for an average log2 luminance: linear between
// the points, constant beyond the ends, none without points.
float compensation(float log_lum) {
 if (settings.compensation_points==0u) {
  return 0.;
 }
 var previous=compensation_point(0u);
 if (log_lum<=previous.x) {
  return previous.y;
 }
 // At most the curve's points, so the loop ends whatever the count says.
 let points=min(settings.compensation_points,EXPOSURE_COMPENSATION_POINTS);
 for(var index=1u;index<points;index++) {
  let pointValue=compensation_point(index);
  if (log_lum<=pointValue.x) {
   return lerp(previous.y,pointValue.y,(log_lum-previous.x)/(pointValue.x-previous.x));
  }
  previous=pointValue;
 }
 return previous.y;
}
[shader("compute")]
[numthreads(1,1,1)]
void compute_average() {
 // The cumulative histogram, clearing the bins for the next frame.
 var histogram_sum=0u;
 for(var i=0u;i<EXPOSURE_HISTOGRAM_BINS;i+=1u) {
  histogram_sum+=histogram[i].load();
  histogram_shared[i].store(histogram_sum);
  histogram[i].store(0u);
 }
 let first_index=uint(float(histogram_sum)*settings.low_percent);
 let last_index=uint(float(histogram_sum)*settings.high_percent);
 var count=0u;
 var sum=0.;
 // Near-black samples position the window but never enter its average.
 var previous=clamp(histogram_shared[0].load(),first_index,last_index);
 for(var i=1u;i<EXPOSURE_HISTOGRAM_BINS;i+=1u) {
  // The bin's samples between the filtered ends.
  let cumulative=clamp(histogram_shared[i].load(),first_index,last_index);
  let bin_count=cumulative-previous;
  previous=cumulative;
  // Bin i of 1 to 62 holds [(i - 1) / 62, i / 62) of the range
  // (color_to_bin) and counts as its midpoint; bin 63 holds what saturated
  // to the range's top.
  let bin_position=select(i==63u, 1., (float(i)-0.5)/62.);
  sum+=float(bin_count)*bin_position;
  count+=bin_count;
 }
 var avg_lum=settings.min_log_lum;
 if (count>0u) {
  avg_lum=sum/float(count)*settings.log_lum_range+settings.min_log_lum;
 }
 // The correction that brings the average to the compensation's stops.
 let target_exposure=compensation(avg_lum)-avg_lum;
 if (settings.reset!=0u) {
  correction[0]=target_exposure;
 } else {
  // Bevy's step, ending on the target: within the transition distance
  // Bevy (and Godot's `exposure_adjust`) scale the remaining delta by
  // speed × time unclamped, which overshoots once a frame lasts longer than
  // distance / speed (a hitch) and oscillates below that frame rate. The
  // factor stops at 1 instead, so the step stops at the delta (and an
  // unbounded frame time takes the whole delta, never 0 × ∞).
  let delta=target_exposure-correction[0];
  if (target_exposure>correction[0]) {
   let speed_down=settings.speed_down*settings.delta_time;
   let exp_down=speed_down/settings.exponential_transition_distance;
   correction[0]=correction[0]+min(speed_down,delta*min(exp_down,1.));
  } else {
   let speed_up=settings.speed_up*settings.delta_time;
   let exp_up=speed_up/settings.exponential_transition_distance;
   correction[0]=correction[0]+max(-speed_up,delta*min(exp_up,1.));
  }
 }
 correction[0]=clamp(correction[0],settings.correction_min,settings.correction_max);
 exposure.Store(int2(0), float4(exp2(settings.stops+correction[0]),0.,0.,0.));
}
