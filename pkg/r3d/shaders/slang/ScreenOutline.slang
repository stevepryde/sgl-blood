// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/fullscreen.slang>
#include "FullscreenVs.slang"
#include <sgl/color_space.slang>
#include <sgl/dimensions.slang>
// Selection outlines (stages::outline). The mask pass draws the selected
// instances depth-only, unjittered, at the output size, through the indexed
// casters (caster.wgsl); `outline_rows` then finds each pixel's nearest
// covered mask pixel along its row within the reach, and whether that
// pixel is in sight, and `outline_composite` the nearest over its column,
// covering the pixel by the distance between their centres: a separable
// distance search, exact within the reach. three.js r187's OutlineNode
// (examples/jsm/tsl/display/OutlineNode.js, MIT) is the structure
// followed: a mask of only the selected objects, a depth comparison into
// visible and hidden, an edge outside the mask composited with a visible
// and a hidden colour; its half-resolution edge detect and blur are
// replaced by this distance (D-79), and nothing of its code is copied.
struct Outline {
 // sRGB-encoded colours with straight alpha.
 float4 visible;
 float4 hidden;
 // Output pixels, 0..=32.
 float width;
 // ceil(width), at most OUTLINE_REACH_MAX.
 uint reach;
 // The render size over the output size, which maps an output pixel to
 // the opaque depth, and how far the frame's jitter moved the depth's
 // samples, in render pixels.
 float2 depth_scale;
 float2 depth_shift;
 float2 padding;
};
// The reach of Outline::MAX_WIDTH (32 output pixels): the cap on the row
// and column searches (AR-12): each one tap at its own pixel and at most
// OUTLINE_REACH_MAX iterations of two taps however the uniform is written.
static const uint OUTLINE_REACH_MAX=32u;
// A row value: the distance to the nearest covered pixel along the row in
// its low seven bits, OUTLINE_NONE where none is within the reach, and
// OUTLINE_VISIBLE where that pixel is in sight.
static const uint OUTLINE_DISTANCE=127u;
static const uint OUTLINE_NONE=127u;
static const uint OUTLINE_VISIBLE=128u;
// The relative margin in device depth (as in view depth, under reversed-Z
// device depth near / distance) within which the selection counts as in
// sight of the opaque depth it is compared with.
static const float OUTLINE_DEPTH_MARGIN=1e-4;
// Whether the output stores what is written in the sRGB encoding (a unorm
// attachment that does not encode), so the colours are written as given;
// else they are decoded to linear for the attachment.
[[vk::constant_id(0)]] const bool OUTLINE_ENCODES_SRGB = false;

[[vk::binding(0, 0)]] ConstantBuffer<Outline> outline;
[[vk::binding(1, 0)]] DepthTexture2D outline_mask;
[[vk::binding(2, 0)]] DepthTexture2D outline_scene_depth;
[[vk::binding(3, 0)]] Texture2D<uint4> outline_row_distances;

// Whether the selection at output pixel `p`, at mask depth `depth`, is in
// sight: at or nearer than the farthest of the four opaque-depth texels
// whose jittered samples surround the pixel's centre, which bracket the
// selection's own surface wherever the opaque depth holds it (exactly where
// it is flat), whatever the jitter and scale between the two.
bool outline_in_sight(int2 p,float depth) {
 let size=int2(textureDimensions(outline_scene_depth));
 let base=int2(floor((float2(p)+.5)*outline.depth_scale+outline.depth_shift-.5));
 let at=clamp(base,int2(0),size-1);
 let next=clamp(base+1,int2(0),size-1);
 let farthest=min(
  min(outline_scene_depth[at],outline_scene_depth[int2(next.x,at.y)]),
  min(outline_scene_depth[int2(at.x,next.y)],outline_scene_depth[next]),
 );
 return depth>=farthest*(1.-OUTLINE_DEPTH_MARGIN);
}

// The row value of the mask pixel `p` at `distance` from the pixel the
// search started at, or OUTLINE_NONE where the selection does not cover it.
uint outline_covered(int2 p,uint distance) {
 if (p.x<0||p.x>=int(textureDimensions(outline_mask).x)) {
  return OUTLINE_NONE;
 }
 let depth=outline_mask[p];
 if (depth<=0.) {
  return OUTLINE_NONE;
 }
 return distance|select(outline_in_sight(p,depth), OUTLINE_VISIBLE, 0u);
}

[shader("fragment")]
uint outline_rows(float4 position : SV_Position) : SV_Target0 {
 let p=int2(position.xy);
 let reach=min(outline.reach,OUTLINE_REACH_MAX);
 // The pixel itself, once; then outward on both sides.
 let centre=outline_covered(p,0u);
 if (centre!=OUTLINE_NONE) {
  return centre;
 }
 for (var distance=1u;distance<=OUTLINE_REACH_MAX;distance++) {
  if (distance>reach) {
   break;
  }
  let left=outline_covered(p-int2(int(distance),0),distance);
  let right=outline_covered(p+int2(int(distance),0),distance);
  // At equal distances, a pixel in sight wins.
  if (left!=OUTLINE_NONE||right!=OUTLINE_NONE) {
   return select(left==OUTLINE_NONE||(right&OUTLINE_VISIBLE)!=0u, right, left);
  }
 }
 return OUTLINE_NONE;
}

// The nearest covered pixel found so far: its squared distance (-1 for
// none) and whether it is in sight.
struct OutlineNearest {
 int squared;
 bool in_sight;
};

// `nearest`, or the covered pixel nearest pixel (x, y) along its row where
// that is nearer to the pixel `dy` rows away; at equal distances, a pixel
// in sight wins.
OutlineNearest outline_nearer(OutlineNearest nearest,int x,int y,uint dy) {
 if (y<0||y>=int(textureDimensions(outline_row_distances).y)) {
  return nearest;
 }
 let row=outline_row_distances[int2(x,y)].r;
 let dx=row&OUTLINE_DISTANCE;
 if (dx==OUTLINE_NONE) {
  return nearest;
 }
 let squared=int(dx*dx+dy*dy);
 let in_sight=(row&OUTLINE_VISIBLE)!=0u;
 if (nearest.squared<0||squared<nearest.squared||(squared==nearest.squared&&in_sight)) {
  return OutlineNearest(squared,in_sight);
 }
 return nearest;
}

[shader("fragment")]
float4 outline_composite(float4 position : SV_Position) : SV_Target0 {
 let p=int2(position.xy);
 let reach=min(outline.reach,OUTLINE_REACH_MAX);
 // Searched outward from the pixel's own row: a covered pixel is inside
 // the selection, which the outline leaves alone, and a row farther than
 // the nearest so far cannot hold a nearer one.
 if ((outline_row_distances[p].r&OUTLINE_DISTANCE)==0u) {
  discard;
 }
 var nearest=outline_nearer(OutlineNearest(-1,false),p.x,p.y,0u);
 for (var dy=1u;dy<=OUTLINE_REACH_MAX;dy++) {
  if (dy>reach||(nearest.squared>=0&&int(dy*dy)>nearest.squared)) {
   break;
  }
  nearest=outline_nearer(nearest,p.x,p.y-int(dy),dy);
  nearest=outline_nearer(nearest,p.x,p.y+int(dy),dy);
 }
 if (nearest.squared<0) {
  discard;
 }
 let coverage=saturate(outline.width+1.-sqrt(float(nearest.squared)));
 if (coverage<=0.) {
  discard;
 }
 let color=select(nearest.in_sight, outline.visible, outline.hidden);
 let rgb=select(OUTLINE_ENCODES_SRGB, color.rgb, srgb_to_linear(color.rgb));
 return float4(rgb,color.a*coverage);
}
