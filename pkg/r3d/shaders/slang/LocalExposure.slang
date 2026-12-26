// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Local exposure (stages/post/local_exposure.rs): the constants its passes
// and the tone map share, the log luminance they grid, and the tone map's
// lookup. Built from Patry, "Real-Time Samurai Cinema" (SIGGRAPH 2021
// Advances, slides 130-146), on Chen, Paris and Durand's bilateral grid
// (SIGGRAPH 2007); no code is ported. The Rust owner of each constant is
// local_exposure.rs, which the layout test ties to these twins.

// Grid cells along the frame's longer side.
static const uint LOCAL_EXPOSURE_CELLS=64u;
// Slices spanning -RANGE..=RANGE stops, 4/3 stop apart.
static const uint LOCAL_EXPOSURE_SLICES=13u;
// The stops about middle grey the grid spans, auto exposure's range.
static const float LOCAL_EXPOSURE_RANGE=8.;
// The pivot: middle grey after the frame's exposure.
static const float LOCAL_EXPOSURE_MIDDLE_GREY=.18;
// Patry's blend: 40% bilateral, 60% wide Gaussian.
static const float LOCAL_EXPOSURE_BILATERAL_SHARE=.4;
// Below this sampled grid weight the neighbourhood is empty and the base
// is the Gaussian alone. A texel's own contribution keeps its own lookup
// above it.
static const float LOCAL_EXPOSURE_MIN_WEIGHT=1e-4;

// V: the exposed colour's log2 luminance in stops about middle grey, within
// the grid's range.
float local_exposure_v(float3 exposed) {
 let stops=log2(max(luminance(exposed),exp2(-24.))/LOCAL_EXPOSURE_MIDDLE_GREY);
 return clamp(stops,-LOCAL_EXPOSURE_RANGE,LOCAL_EXPOSURE_RANGE);
}

// V's position along the slices, 0 at -RANGE and SLICES - 1 at +RANGE.
float local_exposure_slice(float v) {
 return (v+LOCAL_EXPOSURE_RANGE)*float(LOCAL_EXPOSURE_SLICES-1u)/(2.*LOCAL_EXPOSURE_RANGE);
}

// `LocalExposureUniform`: the authored contrasts while the lookup runs.
struct LocalExposure {
 float highlight_contrast;
 float shadow_contrast;
 // 0 while local exposure is off: the tone map takes no sample.
 uint enabled;
 uint _padding;
};

// The multiplier local exposure applies to the exposed colour at `uv`:
// 2^((c - 1) B), Patry's Io = c (B - M) + d (Ii - B) + M with d = 1 and
// M = 0 in V. B is 40% the grid sliced at the pixel's own V (trilinear,
// normalised by its weight; the grid holds V / RANGE) and 60% the
// upsampled Gaussian base, or the Gaussian alone where the grid holds no
// weight. c is the highlight contrast above middle grey, the shadow
// contrast below.
float local_exposure_multiplier(
 Texture3D<float4> grid,
 Texture2D<float4> base,
 SamplerState linearValue,
 float2 uv,
 float3 exposed,
 float2 contrasts) {
 let z=(local_exposure_slice(local_exposure_v(exposed))+.5)/float(LOCAL_EXPOSURE_SLICES);
 let cell=grid.SampleLevel(linearValue, float3(uv,z), 0.).rg;
 let gaussian=base.SampleLevel(linearValue, uv, 0.).r;
 var b=gaussian;
 if (cell.y>=LOCAL_EXPOSURE_MIN_WEIGHT) {
  b=lerp(gaussian,LOCAL_EXPOSURE_RANGE*cell.x/cell.y,LOCAL_EXPOSURE_BILATERAL_SHARE);
 }
 let c=select(b>0., contrasts.x, contrasts.y);
 return exp2((c-1.)*b);
}
