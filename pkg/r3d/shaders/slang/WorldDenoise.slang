// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "ReflectionGbuffer.slang"
#include "Depth.slang"
#include "WorldCommon.slang"
#include "TemporalReprojection.slang"
#include "ReflectionReprojection.slang"

// Denoises world-space reflection rays: Wicked Engine's (revision
// 2ff1d9e7b36091d6edf9f823af77e6bc9af20e3b, MIT, see LICENSE-wicked.txt)
// shaders/ssr_resolveCS.hlsl (BRDF-weighted spatial ray reuse),
// ssr_temporalCS.hlsl (its colour accumulation in temporal_reprojection.wgsl,
// its variance here) and ssr_upsampleCS.hlsl (bilateral upsample), with D_GGX
// and V_SmithGGXCorrelated from brdf.hlsli, as Wicked's RT reflections run
// them. Modified: translated to WGSL; alpha carries the share of rays that hit
// (premultiplied radiance), weighted like colour, by the resolve's tone map
// too, where Wicked's weighs colour alone (D-119); a pixel that traced nothing
// contributes no weight; loads outside the grid are skipped or clamped where
// HLSL would read zero; the resolve's first tap is the texel's own ray and
// its others are scattered about the texel's centre, over a footprint that
// narrows to nothing as roughness falls to 0, where Wicked scatters all four
// about the texel's corner over at least two texels (D-119, at
// world_resolve); a neighbour off the grid is skipped rather than read as
// the edge pixel; the temporal pass keeps its own reduced-grid depth
// history, and takes a traced surface under a blended receiver, where the
// classification traced no ray and the motion is the receiver's, as
// Wicked's temporal pass takes one that needs no reflection, storing no
// depth there (0, the sky's), against which the surface fails the
// disocclusion test once uncovered (#774); the upsample's blur skips a
// neighbour under a blended receiver as Wicked's skips one that needs no
// reflection, since it holds no rays and would fade the opaque pixels
// beside the receiver toward their fallback (#806); the upsample reads the
// reduced grid, at the pixel and at each blur tap, by the hardware's
// bilinear filter as Wicked's does only where all four texels the read
// takes hold rays, as the temporal pass records them (its variance
// target's second channel); where some do not, it weights the four by the
// filter's weights where they hold rays and 0 where they do not and
// renormalises, as Godot Engine's half-resolution SSR resolve
// (servers/rendering/renderer_rd/shaders/effects/
// screen_space_reflection_resolve.glsl, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable, MIT, see
// LICENSE-godot.txt) weights its four by its bilateral weights, the empty
// colour where none does, so a texel that holds no rays (an opaque surface
// the screen-space method does not trace, or one under a receiver) no
// longer takes up to 75% of a traced pixel's reflection beside it to its
// fallback (#811); the variance read beside it takes the same weights,
// since a texel without rays stores 0 there, which would stop the blur
// beside the edge; Wicked's upsample is unchanged at its current master
// (55fca37716f1079a27df4859147f71b8f215d453) and Godot's resolve at
// 203bf0a23fd7d90a860917e66de08e20d2596244, while Bevy (9d12036) and
// Filament (ef1a133) trace their SSR at full resolution and FidelityFX
// SSSR (c6efa6b) denoises at full resolution, so none has such a read;
// each workgroup reads its texels' records once into a flag and takes
// Wicked's reads unchanged where they all hold rays (and, since #815, none
// is at an edge), and a read whose four do, at weight 1, is the hardware's
// anywhere, so pixels away from a texel without rays are Wicked's to the
// bit; with no such texel in view that costs about
// 0.05 ms of the denoise passes' 2.15 ms at 1920x1080 on an Apple M5,
// where testing the G-buffer at every read doubled them; the resolve reads
// radiance above binary16's range (+infinity) as its largest finite value,
// as FSR's PrepareRgb clamps its input, so its tone map makes no inf / inf,
// and keeps its inverse within that range (#464). At a silhouette or a
// crease the reduced texels on either side are different surfaces, judged
// at their selected pixels, and Wicked's passes mix them: its resolve
// reuses any neighbour of depth above 0, and its upsample reads the four
// texels by the filter alone, so the farther surface's pixels took up to
// 0.72 of the nearer one's reflection (#815). The resolve now weighs a
// reused ray by Godot's depth term too (world_same_depth), with no load
// more, the BRDF weight it already takes standing for the normal at a
// crease; FidelityFX SSSR's denoiser weighs its prefilter's neighbours by
// normal and linear depth (ffx_denoiser_reflections_prefilter.h, sigmas 512
// and 4 at c6efa6b) but compares full-resolution pixels, and the texels'
// weight keeps one owner, Godot's. The upsample reads a window by Godot's
// half-resolution resolve weights (world_same_surface against the reading
// pixel's surface, renormalised) where the temporal pass records an edge
// or a texel without rays in it, and Wicked's hardware read elsewhere.
// Godot weighs every read: done at all of the upsample's (the pixel and
// its blur taps), that took the denoise passes from 1.9-2.0 to 3.5-3.7 ms
// at 1920x1080 on an Apple M5, since on a slope its weight is never 1. The
// gate is SGL3D's own: the temporal pass, which has each texel's judged
// surface, marks a texel at an edge where world_surface_edge finds a
// neighbour below one half, Godot's depth term taken on the texel's
// departure from the line through its neighbours (SVGF's slope
// compensation), so a plane at any slope takes the hardware's reads and a
// silhouette or a crease does not; one half is where a neighbour counts for
// less on this surface than off it (world_texel_edge). That costs about 7%
// of the denoise passes on a frame without silhouettes.
[[vk::binding(8, 0)]] SamplerState linear_sampler;

// Walter et al. 2007; Heitz 2014 (Wicked brdf.hlsli, mediump-saturated).
float world_d_ggx(float roughness,float nh) {
 let one=1.-nh*nh;
 let a=nh*roughness;
 let k=roughness/(one+a*a);
 return min(k*k*(1./WORLD_PI),WORLD_HALF_MAX);
}
float world_v_smith(float roughness,float nv,float nl) {
 let a2=roughness*roughness;
 let lambda_v=nl*sqrt((nv-a2*nv)*nv+a2);
 let lambda_l=nv*sqrt((nl-a2*nl)*nl+a2);
 return min(.5/(lambda_v+lambda_l),WORLD_HALF_MAX);
}
bool world_in_grid(int2 p,float4 size) {
 return all(p>=int2(0)) && all(p<int2(size.xy));
}

// Resolve.
// The denoiser's tile list (world_reflections_classify.wgsl,
// world_prepare_tiles), over which each pass dispatches in rows of
// WORLD_GROUP_ROW workgroups, `per` workgroups a tile: the entry workgroup
// `group` takes, which past the list's end is WORLD_TILE_NONE.
[[vk::binding(60, 0)]] StructuredBuffer<WorldTile> denoise_tiles;
uint world_denoise_entry(uint2 group,uint per) {
 return denoise_tiles[(group.y*WORLD_GROUP_ROW+group.x)/per].entry;
}
// Read classification's choice even for neighbours across tile boundaries.
int2 world_receiver_pixel(int2 p) {
 let block=uint2(p);
 let tile=world_tile_index(block/WORLD_TILE);
 let local=block%WORLD_TILE;
 let lane=local.y*WORLD_TILE+local.x;
 let word=denoise_tiles[tile].offsets[lane/WORLD_BLOCKS_PER_WORD];
 let offset=(word>>world_offset_shift(lane))%WORLD_BLOCK_PIXELS;
 return int2(block*WORLD_DOWNSCALE+world_block_offset(offset));
}
[[vk::binding(10, 0)]] Texture2D<float4> ray_indirect;
[[vk::binding(11, 0)]] Texture2D<float4> ray_direction_pdf;
[[vk::binding(12, 0)]] Texture2D<float4> ray_length;
[[vk::binding(20, 0)]] [format("rgba16f")] WTexture2D<float4> resolve_output;
[[vk::binding(21, 0)]] [format("r32f")] WTexture2D<float4> resolve_variance_output;
[[vk::binding(22, 0)]] [format("r32f")] WTexture2D<float4> reprojection_output;
// The side, in tracing texels, of the square the resolve scatters its reused
// rays over, at perceptual roughness 0 and from 0.2. Wicked's is 2 to 8
// (ssr_resolveCS.hlsl 16, "good to have a min size as downsample scale"),
// which reads a mirror's neighbours' rays into it; from 0, as DiligentFX's
// spatial reconstruction takes its radius (lerp(0.0, SpatialReconstructionRadius,
// saturate(5 * Roughness)), SSR_ComputeSpatialReconstruction.fx 137-138 at
// f26cfe5b901bf180c4a3c9bbd4d5df0b96536d4b, Apache-2.0), a footprint under
// one texel (roughness under 0.025) holds the texel's own ray alone (D-119).
static const float2 RESOLVE_SPATIAL_SIZE_MIN_MAX=float2(0.,8.);
static const uint RESOLVE_SPATIAL_RECONSTRUCTION_COUNT=4u;
// The weight a ray of unit direction `l`, drawn with density `pdf`, takes
// in the resolve of a receiver of view `v`, normal `n`, perceptual
// `roughness` and clamped n.v `nv`: the receiver's BRDF for it times n.l,
// over that density (Wicked's GetWeight). A ray straight back along the
// view has no half vector to take the BRDF at, and no weight.
float world_ray_weight(float3 l,float pdf,float3 v,float3 n,float roughness,float nv) {
 let sum=l+v;
 if (dot(sum,sum)<=0.) {
  return 0.;
 }
 let h=normalize(sum);
 let nh=clamp(dot(n,h),0.,1.);
 let nl=clamp(dot(n,l),0.,1.);
 let alpha=clamp(roughness,WORLD_MIN_ROUGHNESS,1.)*clamp(roughness,WORLD_MIN_ROUGHNESS,1.);
 let brdf=world_v_smith(alpha,nv,nl)*world_d_ggx(alpha,nh)*nl;
 return brdf/max(pdf,.00001);
}
float world_resolve_weight(int2 neighbor,float3 v,float3 n,float roughness,float nv) {
 let direction_pdf=ray_direction_pdf[neighbor];
 if (direction_pdf.w<=0.) {
  return 0.;
 }
 return world_ray_weight(normalize(direction_pdf.xyz),direction_pdf.w,v,n,roughness,nv);
}
// Hammersley with a random shift (Wicked ssr_resolveCS.hlsl).
float2 world_hammersley(uint index,uint count,uint2 random) {
 var bits=index;
 bits=(bits<<16u)|(bits>>16u);
 bits=((bits&0x55555555u)<<1u)|((bits&0xAAAAAAAAu)>>1u);
 bits=((bits&0x33333333u)<<2u)|((bits&0xCCCCCCCCu)>>2u);
 bits=((bits&0x0F0F0F0Fu)<<4u)|((bits&0xF0F0F0F0u)>>4u);
 bits=((bits&0x00FF00FFu)<<8u)|((bits&0xFF00FF00u)>>8u);
 let radical=float(bits^random.y)*2.3283064365386963e-10;
 return float2(frac(float(index)/float(count)+float(random.x&0xffffu)/65536.),radical);
}
// A workgroup a listed tile; a retiring tile's texels cleared.
[shader("compute")]
[numthreads(WORLD_TILE,WORLD_TILE,1)]
void world_resolve(uint3 group : SV_GroupID,uint3 local : SV_GroupThreadID) {
 let entry=world_denoise_entry(group.xy,1u);
 let id=world_unpack_tile(entry)*WORLD_TILE+local.xy;
 if (entry==WORLD_TILE_NONE || !world_in_grid(int2(id),world.reduced)) {
  return;
 }
 let p=int2(id);
 if ((entry&WORLD_TILE_RETIRES)!=0u) {
  resolve_output.Store(p, float4(0.));
  resolve_variance_output.Store(p, float4(0.));
  reprojection_output.Store(p, float4(0.));
  return;
 }
 let receiver=world_receiver(world_receiver_pixel(p));
 if (!receiver.traced) {
  resolve_output.Store(p, ray_indirect[p]);
  resolve_variance_output.Store(p, float4(0.));
  reprojection_output.Store(p, float4(0.));
  return;
 }
 // Reconstruct at the reduced texel centre, where temporal_accumulate
 // reprojects the virtual point, independent of the ray's sampling jitter.
 let uv=(float2(id)+.5)*world.reduced.zw;
 let position=world_position(uv,receiver.depth);
 let v=normalize(world.eye.xyz-position);
 let n=receiver.normal;
 let nv=clamp(dot(n,v),0.,1.);
 // Roughness 0.2 is the destination.
 let spatial=lerp(RESOLVE_SPATIAL_SIZE_MIN_MAX.x,RESOLVE_SPATIAL_SIZE_MIN_MAX.y,clamp(receiver.roughness*5.,0.,1.));
 var result=float4(0.);
 var weight_sum=0.;
 var mean=0.;
 var s=0.;
 var closest_length=0.;
 let random=world_random_bits(id,world.resolve_sequence);
 for(var i=0u;i<RESOLVE_SPATIAL_RECONSTRUCTION_COUNT;i++) {
  // The first tap is the texel's own ray, the one drawn for this receiver;
  // the others scatter about the texel's centre, so a footprint under one
  // texel reads no other and a wider one reaches as far each way. Wicked
  // scatters all four about the texel's corner (ssr_resolveCS.hlsl
  // 126-128), half a texel up and left of it (D-119).
  var offset=float2(0.);
  if (i>0u) {
   offset=(world_hammersley(i,RESOLVE_SPATIAL_RECONSTRUCTION_COUNT,random)-float2(.5))*spatial;
  }
  let neighbor=int2(floor(float2(p)+.5+offset));
  if (!world_in_grid(neighbor,world.reduced)) {
   continue;
  }
  let neighbor_depth=world_depth[world_receiver_pixel(neighbor)];
  if (neighbor_depth<=0.) {
   continue;
  }
  let weight=world_resolve_weight(neighbor,v,n,receiver.roughness,nv)*world_same_depth(neighbor_depth,receiver.depth);
  // Tone mapped whole: the share of rays that hit takes the weight its
  // premultiplied radiance takes, where Wicked's takes colour alone
  // (ssr_resolveCS.hlsl 136 and 152), so the round trip is an average of
  // whole samples weighted by 1 / (1 + luminance) and a bright hit counts
  // for as little of the coverage as of the radiance (D-119).
  var color=min(ray_indirect[neighbor],float4(WORLD_HALF_MAX));
  color/=1.+luminance(color.rgb);
  result+=color*weight;
  weight_sum+=weight;
  // Weighted incremental variance.
  if (weight_sum>0.) {
   let sample_luminance=luminance(color.rgb);
   let old=mean;
   mean+=weight/weight_sum*(sample_luminance-old);
   s+=weight*(sample_luminance-old)*(sample_luminance-mean);
  }
  if (weight>.001) {
   closest_length=max(closest_length,ray_length[neighbor].x);
  }
 }
 var variance=0.;
 if (weight_sum>0.) {
  result/=weight_sum;
  result/=1.-luminance(result.rgb);
  variance=s/weight_sum;
 }
 // Post-projection depth of the reflected point, for hit reprojection.
 let reprojection=reflection_virtual_depth(receiver.depth,distance(world.eye.xyz,position),closest_length);
 resolve_output.Store(p, clamp(result,float4(.00001),float4(WORLD_HALF_MAX)));
 resolve_variance_output.Store(p, float4(variance));
 reprojection_output.Store(p, float4(reprojection));
}

// Temporal.
[[vk::binding(30, 0)]] Texture2D<float4> temporal_current;
[[vk::binding(31, 0)]] Texture2D<float4> temporal_history;
[[vk::binding(32, 0)]] Texture2D<float4> temporal_variance_current;
[[vk::binding(33, 0)]] Texture2D<float4> temporal_variance_history;
[[vk::binding(34, 0)]] Texture2D<float4> temporal_reprojection;
[[vk::binding(35, 0)]] Texture2D<float4> world_motion;
[[vk::binding(36, 0)]] Texture2D<float4> temporal_depth_history;
[[vk::binding(40, 0)]] [format("rgba16f")] WTexture2D<float4> temporal_output;
// x variance, y zero without rays, otherwise 1 + roughness (negative at
// an edge), zw octahedral world normal. Keep the previous lobe in the
// existing history pair, with the sign carrying the upsample's edge bit.
[[vk::binding(41, 0)]] [format("rgba16f")] WTexture2D<float4> temporal_variance_output;
[[vk::binding(42, 0)]] [format("r32f")] WTexture2D<float4> temporal_depth_output;
static const float VARIANCE_TEMPORAL_RESPONSE=.9;
// The temporal pass's tile: its workgroup's texels and the texel beyond
// each side of them (not the corners, which no texel's neighbours reach), in
// a square of TEMPORAL_TILE, at their selected pixels: xyz
// the normal, w the roughness; and their depths.
static const uint TEMPORAL_TILE=10u;
groupshared float4 temporal_normals[100];
groupshared float temporal_depths[100];
groupshared int2 temporal_pixels[100];
void world_tile_store(uint2 at,int2 pixel,WorldReceiver receiver) {
 let index=at.y*TEMPORAL_TILE+at.x;
 temporal_normals[index]=float4(receiver.normal,receiver.roughness);
 temporal_depths[index]=receiver.depth;
 temporal_pixels[index]=pixel;
}
WorldSurface world_tile(uint2 at) {
 let index=at.y*TEMPORAL_TILE+at.x;
 let normal=temporal_normals[index];
 return WorldSurface(temporal_depths[index],normal.xyz,normal.w);
}
// The place in the tile of the texel beyond the workgroup that thread
// `index` loads, for the first 32 threads: 8 above, 8 below, 8 left and 8
// right.
uint2 world_tile_border(uint index) {
 let along=index%8u+1u;
 switch (index/8u) {
  case 0u: {
   return uint2(along,0u);
  }
  case 1u: {
   return uint2(along,TEMPORAL_TILE-1u);
  }
  case 2u: {
   return uint2(0u,along);
  }
  default: {
   return uint2(TEMPORAL_TILE-1u,along);
  }
 }
}
// Move one pixel along a row or column only on continuous depth. Check a
// third collinear pixel beyond the pair to avoid stepping onto an occluder.
// At a viewport boundary use the other extension, or keep the selected
// depth when neither exists. Device depth is affine over a perspective plane.
float world_aligned_depth(int2 pixel,float depth,int2 anchor) {
 if (all(pixel==anchor)) {
  return depth;
 }
 let delta=pixel-anchor;
 let ahead=world_in_grid(pixel+delta,world.full);
 let extension=select(ahead, pixel+delta, anchor-delta);
 if (!world_in_grid(extension,world.full)) {
  return depth;
 }
 let reference=world_depth[anchor];
 let extra=world_depth[extension];
 let departure=extra+select(ahead, reference, depth)-2.*select(ahead, depth, reference);
 return select(reference>0. && extra>0. && world_depth_exponent(departure)<=WORLD_LN_2, reference, depth);
}
// Where the neighbour's selected pixel lies on a different row (column),
// align its depth to the centre's row (column) before interpolating along
// the axis. Otherwise even the exact axial distances miss a transverse tilt.
bool world_axis_edge(int2 p,uint2 at,WorldSurface texel,int2 axis) {
 let before=world_in_grid(p-axis,world.reduced);
 let after=world_in_grid(p+axis,world.reduced);
 let left=uint2(int2(at)-axis);
 let right=uint2(int2(at)+axis);
 let a=world_tile(left);
 let b=world_tile(right);
 var departure=0.;
 if (before && after) {
  let center=temporal_pixels[at.y*TEMPORAL_TILE+at.x];
  let prev=temporal_pixels[left.y*TEMPORAL_TILE+left.x];
  let next=temporal_pixels[right.y*TEMPORAL_TILE+right.x];
  let left_delta=(center-prev)*axis;
  let right_delta=(next-center)*axis;
  let l=left_delta.x+left_delta.y;
  let r=right_delta.x+right_delta.y;
  let za=world_aligned_depth(prev,a.depth,center-l*axis);
  let zb=world_aligned_depth(next,b.depth,center+r*axis);
  // Twice the residual preserves the original equal-spacing edge scale.
  departure=2.*(lerp(za,zb,float(l)/float(l+r))-texel.depth);
 }
 return (before && world_surface_edge(departure,texel,a)) || (after && world_surface_edge(departure,texel,b));
}
// Whether texel `p`, at `at` in the tile, is at an edge with any of its
// four neighbours. The edge is where world_same_surface, its depth term on
// the departure from the line, falls below one half: where a neighbour
// counts for less on this surface than off it. Above one half Godot's read
// would still take that neighbour at more than half its weight, so a
// window the upsample leaves to the hardware's read differs from Godot's by
// no more than that allows. A surface curved enough to depart by more
// counts as an edge too, which is only slower.
bool world_texel_edge(int2 p,uint2 at) {
 let texel=world_tile(at);
 return world_axis_edge(p,at,texel,int2(1,0)) || world_axis_edge(p,at,texel,int2(0,1));
}
// FidelityFX reflections (c6efa6b, ffx_denoiser_reflections_reproject.h,
// PickReprojection) compares previous normals and roughness. Apply our
// spatial lobe criterion to every contributing colour tap after the depth
// search, so neither a fallback nor a filtered read can cross a crease.
bool world_history_matches(float2 uv,WorldSurface surface) {
 let pos=uv*world.reduced.xy-.5;
 let base=int2(floor(pos));
 let f=frac(pos);
 for(var i=0u;i<WORLD_BLOCK_PIXELS;i++) {
  let offset=world_block_offset(i);
  if (any((offset!=uint2(0u)) & (f==float2(0.)))) {
   continue;
  }
  let q=world_texel_clamped(base+int2(offset));
  let tap=temporal_variance_history[q];
  let previous=WorldSurface(0.,octahedral_decode(tap.zw),abs(tap.y)-1.);
  if (tap.y==0. || world_surface_edge(0.,surface,previous)) {
   return false;
  }
 }
 return true;
}
// A workgroup a listed tile; a retiring tile's texels cleared, its depth
// the sky's, which disocclusion rejects.
[shader("compute")]
[numthreads(WORLD_TILE,WORLD_TILE,1)]
void world_temporal(uint3 group : SV_GroupID,uint3 local : SV_GroupThreadID) {
 let entry=world_denoise_entry(group.xy,1u);
 if (entry==WORLD_TILE_NONE) {
  return;
 }
 let origin=world_unpack_tile(entry)*WORLD_TILE;
 let p=int2(origin+local.xy);
 if ((entry&WORLD_TILE_RETIRES)!=0u) {
  if (world_in_grid(p,world.reduced)) {
   temporal_output.Store(p, float4(0.));
   temporal_variance_output.Store(p, float4(0.));
   temporal_depth_output.Store(p, float4(0.));
  }
  return;
 }
 let last=int2(world.reduced.xy)-int2(1);
 let pixel=world_receiver_pixel(min(p,last));
 let receiver=world_receiver(pixel);
 world_tile_store(local.xy+uint2(1u),pixel,receiver);
 let thread=local.y*8u+local.x;
 if (thread<32u) {
  let at=world_tile_border(thread);
  let t=int2(origin+at)-int2(1);
  let border=world_receiver_pixel(clamp(t,int2(0),last));
  world_tile_store(at,border,world_receiver(border));
 }
 GroupMemoryBarrierWithGroupSync();
 if (!world_in_grid(p,world.reduced)) {
  return;
 }
 let covered=receiver.traced && world_under_receiver(pixel,receiver.depth);
 // R-21 samples a regular depth grid. Keep the ray and its motion at
 // the chosen pixel but evaluate the plane at the same point every frame.
 // Align the two axes separately: even a corner block has an extension
 // on each axis where the diagonal can run off both sides of the screen.
 let first=p*int(WORLD_DOWNSCALE);
 let zx=world_aligned_depth(pixel,receiver.depth,int2(first.x,pixel.y));
 let zy=world_aligned_depth(pixel,receiver.depth,int2(pixel.x,first.y));
 let aligned=zx+(zy-receiver.depth);
 let depth=select(aligned>0., aligned, receiver.depth);
 temporal_depth_output.Store(p, float4(select(covered, 0., depth)));
 let current=temporal_current[p];
 let holds_rays=receiver.traced && !covered;
 var record=float3(0.);
 if (holds_rays) {
  let sign=select(world_texel_edge(p,local.xy+uint2(1u)), -1., 1.);
  record=float3(sign*(1.+receiver.roughness),octahedral_encode(receiver.normal));
 }
 if (world.frame==0u) {
  temporal_output.Store(p, current);
  temporal_variance_output.Store(p, float4(temporal_variance_current[p].x,record));
  return;
 }
 if (!holds_rays) {
  temporal_output.Store(p, current);
  temporal_variance_output.Store(p, float4(0.,record));
  return;
 }
 let view=TemporalView(world.reprojection,world.reduced,world.previous_near,world.eye.w,world.jitter_delta);
 let motion=world_motion[pixel];
 let accumulated=temporal_accumulate(view,p,current,motion,temporal_reprojection[p].x,depth);
 if (accumulated.disocclusion<=DISOCCLUSION_THRESHOLD || !temporal_saturated(accumulated.uv) ||
    !world_history_matches(accumulated.uv,world_surface(receiver))) {
  // White variance on disocclusion hides temporal artifacts.
  temporal_output.Store(p, current);
  temporal_variance_output.Store(p, float4(1.,record));
  return;
 }
 let current_variance=temporal_variance_current[p].x;
 let previous_variance=temporal_variance_history.SampleLevel(linear_sampler, accumulated.uv, 0.).x;
 let variance=lerp(current_variance,previous_variance,VARIANCE_TEMPORAL_RESPONSE);
 temporal_output.Store(p, max(float4(0.),accumulated.color));
 temporal_variance_output.Store(p, float4(max(0.,variance),record));
}

// Upsample.
[[vk::binding(50, 0)]] Texture2D<float4> upsample_temporal;
// The temporal pass's variance target: x the variance, y the texel's
// record (0 without rays, positive with, negative with rays at an edge).
[[vk::binding(51, 0)]] Texture2D<float4> upsample_variance;
[[vk::binding(52, 0)]] [format("rgba16f")] WTexture2D<float4> upsample_output;
static const float UPSAMPLE_DEPTH_THRESHOLD=10000.;
static const float UPSAMPLE_NORMAL_THRESHOLD=1.;
// Larger variance values use stronger blur; variance must exceed the exit
// threshold to accept blur.
static const float UPSAMPLE_VARIANCE_ESTIMATE_THRESHOLD=.015;
static const float UPSAMPLE_VARIANCE_EXIT_THRESHOLD=.005;
static const float UPSAMPLE_RADIUS_MAX=2.;
static const float UPSAMPLE_BILATERAL_SIGMA=.9;
// The upsample's workgroups: squares of UPSAMPLE_GROUP full-resolution
// pixels, which read the record of each reduced texel their reads take
// once, a texel a thread. Their pixels and blur taps span the group and
// UPSAMPLE_RADIUS_MAX pixels each side, 12 in all, whose bilinear reads take
// 8 texels on each axis where the reduced grid has at most half the pixels,
// so the window is the group's size. Four to a denoiser tile, whose side
// is twice the group's.
static const uint UPSAMPLE_GROUP=8u;
// Not 0 where a texel of the window holds no rays or is at an edge.
groupshared Atomic<uint> upsample_edge;
// The reduced grid's texel coordinates at full-resolution `uv`, as the
// bilinear filter places its texel centres.
float2 world_reduced_coord(float2 uv) {
 return uv*world.reduced.xy-.5;
}
// The first texel of the window of the workgroup over the square `group`
// of the full grid's UPSAMPLE_GROUP-pixel squares: the first that the read
// at its first blur tap takes.
int2 world_window_first(uint2 group) {
 let first=int2(group*UPSAMPLE_GROUP)-int2(int(UPSAMPLE_RADIUS_MAX));
 return int2(floor(world_reduced_coord((float2(first)+.5)*world.full.zw)));
}
// Reduced texel `t`, clamped to the grid as the sampler clamps it.
int2 world_texel_clamped(int2 t) {
 return clamp(t,int2(0),int2(world.reduced.xy)-int2(1));
}
// A reduced texel: whether it holds rays, and its surface.
struct WorldTexel {
 bool holds_rays;
 WorldSurface surface;
};
// Reduced texel `t`: whether it holds rays, as the temporal pass records
// it, and the selected pixel's surface, which reads in
// a flagged window load where they take the texel. Loading the window's
// texels once a workgroup instead costs every workgroup, flagged or not,
// about a tenth of the denoise passes at 1920x1080 on an Apple M5, though
// it runs in flagged windows alone.
WorldTexel world_texel(int2 t) {
 let clamped=world_texel_clamped(t);
 let holds_rays=upsample_variance[clamped].y!=0.;
 return WorldTexel(holds_rays,world_surface(world_receiver(world_receiver_pixel(clamped))));
}
// The weight reduced texel `t` takes in a read for `surface`: 0 where it
// holds no rays, else how far it is that surface (world_same_surface).
float world_texel_weight(int2 t,WorldSurface surface) {
 let texel=world_texel(t);
 return select(texel.holds_rays, world_same_surface(texel.surface,surface), 0.);
}
// The four reduced texels a bilinear read at full-resolution `uv` for
// `surface` takes (the first; the rest follow at +x, +y and +xy, clamped to
// the grid as the sampler clamps them), the filter's weight of each in
// that order times its own (world_texel_weight), and whether every own
// weight is 1.
struct WorldFootprint {
 int2 texel;
 float4 weights;
 bool whole;
};
WorldFootprint world_footprint(float2 uv,WorldSurface surface) {
 let coord=world_reduced_coord(uv);
 let first=floor(coord);
 let f=coord-first;
 let texel=int2(first);
 let own=float4(
  world_texel_weight(texel,surface),
  world_texel_weight(texel+int2(1,0),surface),
  world_texel_weight(texel+int2(0,1),surface),
  world_texel_weight(texel+int2(1,1),surface));
 let bilinear=float4((1.-f.x)*(1.-f.y),f.x*(1.-f.y),(1.-f.x)*f.y,f.x*f.y);
 return WorldFootprint(texel,bilinear*own,all(own==float4(1.)));
}
// The reduced grid `reduced` at `uv` from the texels of `footprint`: the
// hardware's bilinear read where every own weight is 1, else their
// weighted sum renormalised, as Godot's half-resolution resolve weights its
// four texels, and the empty colour where nothing is left.
float4 world_upsample_read(Texture2D<float4> reduced,float2 uv,WorldFootprint footprint) {
 if (footprint.whole) {
  return reduced.SampleLevel(linear_sampler, uv, 0.);
 }
 let total=dot(footprint.weights,float4(1.));
 if (total<=0.) {
  return float4(0.);
 }
 let last=int2(world.reduced.xy)-int2(1);
 let t=footprint.texel;
 let w=footprint.weights;
 return (reduced[clamp(t,int2(0),last)]*w.x
  +reduced[clamp(t+int2(1,0),int2(0),last)]*w.y
  +reduced[clamp(t+int2(0,1),int2(0),last)]*w.z
  +reduced[clamp(t+int2(1,1),int2(0),last)]*w.w)/total;
}
// Four workgroups a listed tile, a quarter each; a retiring tile's pixels
// cleared.
[shader("compute")]
[numthreads(UPSAMPLE_GROUP,UPSAMPLE_GROUP,1)]
void world_upsample(uint3 group : SV_GroupID,uint3 local : SV_GroupThreadID) {
 if (all(local.xy==uint2(0))) { upsample_edge.store(0u); }
 GroupMemoryBarrierWithGroupSync();
 let entry=world_denoise_entry(group.xy,4u);
 if (entry==WORLD_TILE_NONE) {
  return;
 }
 let quarter=(group.y*WORLD_GROUP_ROW+group.x)%4u;
 let square=world_unpack_tile(entry)*2u+uint2(quarter%2u,quarter/2u);
 let id=square*UPSAMPLE_GROUP+local.xy;
 if ((entry&WORLD_TILE_RETIRES)!=0u) {
  if (world_in_grid(int2(id),world.full)) {
   upsample_output.Store(int2(id), float4(0.));
  }
  return;
 }
 let texel=world_texel_clamped(world_window_first(square)+int2(local.xy));
 if (upsample_variance[texel].y<=0.) {
  upsample_edge.or(1u);
 }
 GroupMemoryBarrierWithGroupSync();
 // Every texel of the window holds rays and none is at an edge: every read
 // is the hardware's, as Wicked's.
 let whole=upsample_edge.load()==0u;
 if (!world_in_grid(int2(id),world.full)) {
  return;
 }
 let p=int2(id);
 let receiver=world_receiver(p);
 if (!receiver.traced) {
  upsample_output.Store(p, float4(0.));
  return;
 }
 let linear_depth=world_linear_depth(receiver.depth);
 let n=receiver.normal;
 let uv=(float2(id)+.5)*world.full.zw;
 var output=float4(0.);
 var variance=0.;
 if (whole) {
  output=upsample_temporal.SampleLevel(linear_sampler, uv, 0.);
  variance=upsample_variance.SampleLevel(linear_sampler, uv, 0.).x;
 } else {
  let footprint=world_footprint(uv,world_surface(receiver));
  output=world_upsample_read(upsample_temporal,uv,footprint);
  variance=world_upsample_read(upsample_variance,uv,footprint).x;
 }
 // Roughness 0.125 is the destination.
 let radius=lerp(0.,select(variance>UPSAMPLE_VARIANCE_ESTIMATE_THRESHOLD, UPSAMPLE_RADIUS_MAX, 0.),clamp(receiver.roughness*8.,0.,1.));
 let sigma=radius*UPSAMPLE_BILATERAL_SIGMA;
 // At most the largest radius, so the loop ends whatever the inputs hold.
 let effective=clamp(int(min(sigma*2.,radius)),0,int(UPSAMPLE_RADIUS_MAX));
 if (variance>UPSAMPLE_VARIANCE_EXIT_THRESHOLD && effective>0) {
  let position=world_position(uv,receiver.depth);
  var result=float4(0.);
  var weight_sum=0.;
  for(var d=0;d<2;d++) {
   let direction=select(d<1, int2(1,0), int2(0,1));
   for(var r=-effective;r<=effective;r++) {
    // The centre, read above, counts at weight 1 on each axis.
    if (r==0) {
     result+=output;
     weight_sum+=1.;
     continue;
    }
    let q=p+direction*r;
    if (!world_in_grid(q,world.full)) {
     continue;
    }
    let sampleValue=world_receiver(q);
    // Don't let invalid roughness samples interfere, nor a neighbour under
    // a receiver, which holds no rays.
    if (!sampleValue.traced || world_under_receiver(q,sampleValue.depth)) {
     continue;
    }
    let sample_uv=(float2(q)+.5)*world.full.zw;
    var color=float4(0.);
    if (whole) {
     color=upsample_temporal.SampleLevel(linear_sampler, sample_uv, 0.);
    } else {
     color=world_upsample_read(upsample_temporal,sample_uv,world_footprint(sample_uv,world_surface(sampleValue)));
    }
    let dq=position-world_position(sample_uv,sampleValue.depth);
    let plane=max(abs(dot(dq,sampleValue.normal)),abs(dot(dq,n)));
    let depth_weight=exp(-(plane/linear_depth)*(plane/linear_depth)*UPSAMPLE_DEPTH_THRESHOLD);
    let normal_error=pow(clamp(dot(sampleValue.normal,n),0.,1.),4.);
    let normal_weight=clamp(1.-(1.-normal_error)*UPSAMPLE_NORMAL_THRESHOLD,0.,1.);
    let gaussian=exp(-(float(r)/sigma)*(float(r)/sigma));
    let weight=gaussian*depth_weight*normal_weight;
    result+=color*weight;
    weight_sum+=weight;
   }
  }
  output=result/weight_sum;
 }
 // Direct rays replace the screen method. Fade their premultiplied
 // radiance and coverage together so probes take the remaining share.
 if (world.direct!=0u) {
  output*=specular_trace_fade(receiver.roughness,sqrt(world.traced),world.fade);
 }
 upsample_output.Store(p, output);
}
