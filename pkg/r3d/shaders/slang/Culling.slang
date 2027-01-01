// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
// The GPU draw lists' layouts and caps (Rust mirror: shading/culling.rs)
// and the clip volume and occlusion tests the cull stage (stages/cull.wgsl)
// makes of a candidate's and a section's bounds. Reads `cull_view`,
// `cull_occlusion` and `cull_pyramid`.
// The most alternatives a mesh registers: a level chain's walk is bounded by
// it (AR-12).
static const uint MAX_MESH_LODS=8u;
// The most sections a mesh holds: a section cull's stride over a mesh is
// bounded by MAX_MESH_SECTIONS / CULL_WORKGROUP (AR-12).
static const uint MAX_MESH_SECTIONS=65536u;
// A GPU-built draw instance's vertices: a section's most triangles, three
// each; past its triangles, a dummy.

// The most workgroups a dispatch takes along x; past it, two dimensions.
static const uint CULL_MAX_WORKGROUPS=65535u;
// DrawCandidate.draw_set of a free slot, and DrawCandidate.chain of a mesh
// without alternatives.
static const uint NO_SET=4294967295u;
static const uint NO_CHAIN=4294967295u;
// A late list entry's level of a candidate drawn at its own mesh, rather
// than at an alternative of its chain.
static const uint NO_LEVEL=4294967295u;
// DrawCandidate.flags: a static instance's mesh that cascades draw from
// their CPU-built indexed list.
static const uint CANDIDATE_INDEXED_CASTER=1u;
// DrawSet.flags: its material casts the directional shadow; it is opaque,
// so a cascade draws its paired sections indexed.
static const uint SET_CASTS_DIRECTIONAL_SHADOW=1u;
static const uint SET_PAIRS=2u;
// CullView.flags: the camera's population (else a cascade's), the clip
// volume test, its near plane, the level of detail, per-candidate
// statistics, paired sections appended to their sets' paired regions, and
// indexed casters left to the view's CPU-built list.
static const uint CULL_CAMERA=1u;
static const uint CULL_FRUSTUM=2u;
static const uint CULL_NEAR=4u;
static const uint CULL_LOD=8u;
static const uint CULL_CANDIDATE_STATISTICS=16u;
static const uint CULL_PAIRED=32u;
static const uint CULL_INDEXED_CASTERS=64u;
// CullOcclusion.flags: the early phase tests against the last submitted
// frame's depth pyramid.
static const uint OCCLUSION_EARLY=1u;
// A view's dispatch buffer: the indirect dispatches the finalizes write,
// three words each, at these words: the early section cull's, the late
// instance cull's and the late section cull's.
static const uint DISPATCH_EARLY_SECTIONS=0u;
static const uint DISPATCH_LATE_INSTANCES=3u;
static const uint DISPATCH_LATE_SECTIONS=6u;
static const uint CULL_DISPATCH_WORDS=9u;
// A view's draws (array<atomic<u32>>): its statistics' words, the sections
// appended and their triangles by mobility, then each set's indirect draws
// (early, late, paired), whose instance count the section cull adds to,
// then, with CULL_CANDIDATE_STATISTICS, each candidate's appended sections
// and triangles from CullView.candidate_statistics.
static const uint CULL_STATISTICS_WORDS=4u;
static const uint CULL_STATIC_SECTIONS=0u;
static const uint CULL_STATIC_TRIANGLES=1u;
static const uint CULL_MOVING_SECTIONS=2u;
static const uint CULL_MOVING_TRIANGLES=3u;
static const uint DRAW_COMMAND_WORDS=5u;
static const uint DRAW_COMMAND_INSTANCE_COUNT=1u;
static const uint CANDIDATE_STATISTICS_WORDS=2u;
// One instance's mesh, which a GPU-built view may draw: its bounds in its
// model's space, its object record's index, its mesh's record word in the
// scene source, its set, its level chain and its mesh's first vertex in its
// set's positions slab, or NO_POSITIONS for a mesh without slab positions,
// and its flags.
struct DrawCandidate {
 float3 bounds_min;
 uint object;
 float3 bounds_max;
 uint mesh;
 uint draw_set;
 uint chain;
 uint positions;
 uint flags;
};
// One alternative of a mesh: its bounds in the base mesh's space, its error
// bound in metres and its mesh's record word.
struct ChainLevel {
 float3 bounds_min;
 float error;
 float3 bounds_max;
 uint mesh;
};
// A mesh's alternatives, detailed to coarse, and the union of their bounds,
// which the instance cull tests before it walks them.
struct LodChain {
 ChainLevel levels[MAX_MESH_LODS];
 float3 bounds_min;
 uint count;
 float3 bounds_max;
};
// What draws with one pipeline and one material: its region of each
// GPU-built view's cluster list, its material's visibility group and
// SET_* bits, and how far its material's shader moves a vertex in its
// mesh's units, by which the cull grows its meshes' and sections' bounds.
[[vk::constant_id(70)]] const bool cull_material_outlines = false;
struct DrawSet {
 uint region;
 uint capacity;
 uint visibility_group;
 uint flags;
 float displacement_bound;
 float outline_pixels;
};
// A clip volume's planes, the near plane last.
static const uint CULL_PLANES=6u;
// One GPU-built view's cull: its clip volume's planes in world space, each
// plane's tolerance row, the level of detail's transforms and render size,
// the early instance cull's candidates and its dispatch's workgroups along
// x, the frame's visibility mask, CULL_* bits, where the per-candidate
// statistics start in its draws, the index of its first late command, its
// late section queue's capacity, and the index of its first paired command
// and where its paired regions start in its cluster list.
struct CullView {
 float4 planes[CULL_PLANES];
 float4 plane_errors[CULL_PLANES];
 float4x4 lod_clip_from_world;
 float4x4 lod_magnitude;
 float2 lod_size;
 uint candidates;
 uint candidate_side;
 uint visibility_mask;
 uint flags;
 uint candidate_statistics;
 uint late_command;
 uint queue_capacity;
 uint paired_command;
 uint paired_region;
 uint output_size;
};
// The camera's occlusion test for a frame, the cull stage's own: the last
// submitted frame's view-projection with that frame's jitter, which the
// early phase projects through, this frame's with its jitter, which the
// late phase projects through, the pyramid's levels the test may read and
// OCCLUSION_* bits.
struct CullOcclusion {
 float4x4 previous;
 float4x4 current;
 uint levels;
 uint flags;
};
// A view's lists: each list's appends, the count its consumer runs over
// (clamped to the list's capacity by a finalize) and that dispatch's
// workgroups along x, then the entries. Of a view's candidate count N: the
// early visible list at [0, N), a candidate and its chosen level's mesh
// record word each, those whose level has more than one section from the
// front (visible_count) and those of at most one from the back
// (single_count); the late list at [N, 2N), the candidates the early phase
// found occluded, each with its level's index in its chain (NO_LEVEL, its
// own mesh); the late visible list at [2N, 3N), those the late instance
// cull passed, as the early visible list holds them; the late section
// queue at [3N, 3N + queue capacity), each section the early phase found
// occluded as its early visible entry's position and the section's. Only a
// view that culls a late phase holds more than the early visible list.

// The world-space plane `plane` in the space of a model at pose `model`:
// dot(plane, model * p) is dot(transpose(model) * plane, p).
float4 cull_plane_in_model(float4 plane,float4x4 model) {
 return float4(dot(plane,model[0]),dot(plane,model[1]),dot(plane,model[2]),dot(plane,model[3]));
}
// Whether any part of the bounds `lo`..`hi` of a model at pose `model` may
// lie inside the view's clip volume: false only when the whole box lies
// outside one plane by more than its tolerance. The planes and tolerance
// rows are view::culling's, built pose-free in double precision; the pose is
// applied here in f32, its rounding covered by the tolerance rows, which
// allow twice what raster's own rounding needs (view::culling::Frustum::planes).
// Nonfinite bounds never reject.
bool cull_reaches(float4x4 model,float3 lo,float3 hi,float2 reach) {
 if ((cull_material_outlines && any(reach>=float2(1.))) ||
    !all_finite(float4(lo,0.)) || !all_finite(float4(hi,0.))) {
  return true;
 }
 let center=float4(lo*0.5+hi*0.5,1.);
 let extent=float4(hi*0.5-lo*0.5,0.);
 let largest=float4(max(abs(lo),abs(hi)),1.);
 let absolute=matrix_absolute(model);
 let planes=select((cull_view.flags&CULL_NEAR)!=0u, CULL_PLANES, CULL_PLANES-1u);
 for(var plane=0u;plane<CULL_PLANES;plane++) {
  if (plane>=planes) {
   break;
  }
  var row=cull_view.planes[plane];
  // Left+right is twice clip W. Reach is a fraction of output width
  // or height. Never change the depth planes or LOD transforms.
  if (cull_material_outlines && plane<4u) {
   row+=(cull_view.planes[0]+cull_view.planes[1])*reach[plane/2u];
  }
  let local=cull_plane_in_model(row,model);
  let tolerance=dot(cull_plane_in_model(cull_view.plane_errors[plane],absolute),largest);
  if (dot(local,center)+dot(abs(local),extent)< -tolerance) {
   return false;
  }
 }
 return true;
}
// The side in texels of the pyramid block an occlusion test reads: the
// finest level's whose block holds the box's rectangle.
static const uint CULL_OCCLUSION_BLOCK=4u;
// Whether the bounds `lo`..`hi` of a model at pose `model`, seen through
// `clip_from_world`, lie wholly behind the depth pyramid: Bevy 9d12036's
// meshlet occlusion test (crates/bevy_pbr/src/meshlet/cull_shared.wesl,
// MIT OR Apache-2.0, see ../../LICENSE-bevy.txt): the box's eight corners
// projected as zeux's approximate projected bounds (project_aabb 83-121),
// its screen rectangle's texels at the finest level whose 4x4 block holds
// it, and the farthest depth there against the box's nearest
// (occlusion_cull_screen_aabb 144-168, sample_hzb and sample_hzb_row
// 123-142). Changed: a box that reaches the near plane is kept by the
// clip-space test of a reversed-Z projection (z > w, or w <= 0), which is
// Bevy's `min w < near` for its projections and holds for any the game
// gives; a box is occluded
// only when its nearest depth is strictly behind the farthest, as Bevy's
// mesh preprocessing compares (mesh_preprocess.wesl 324), so a surface
// facing the camera square on is not hidden by its own depth; a rectangle
// that needs a level past the pyramid's built ones, and nonfinite bounds,
// are kept.
int cull_vec4_exp(float4 v) {
 let s=max(max(abs(v.x),abs(v.y)),max(abs(v.z),abs(v.w)));
 return int((asuint(s)>>23u)&0xffu);
}
int cull_mat4_exp(float4x4 m) {
 return max(
  max(cull_vec4_exp(m[0]),cull_vec4_exp(m[1])),
  max(cull_vec4_exp(m[2]),cull_vec4_exp(m[3])),
 );
}
bool cull_occluded(float4x4 clip_from_world,float4x4 model,float3 lo,float3 hi,float2 reach) {
 if ((cull_material_outlines && any(reach>=float2(1.))) ||
    !all_finite(float4(lo,0.)) || !all_finite(float4(hi,0.))) {
  return false;
 }
 let vp_exp=cull_mat4_exp(clip_from_world);
 let model_exp=cull_mat4_exp(model);
 if (vp_exp>=255 || model_exp>=255 || vp_exp+model_exp>=372) {
  return false;
 }
 let clip_from_local=mul(model, clip_from_world);
 let largest=max(abs(lo),abs(hi));
 let ex=int((asuint(largest.x)>>23u)&0xffu);
 let ey=int((asuint(largest.y)>>23u)&0xffu);
 let ez=int((asuint(largest.z)>>23u)&0xffu);
 let c0e=cull_vec4_exp(clip_from_local[0]);
 let c1e=cull_vec4_exp(clip_from_local[1]);
 let c2e=cull_vec4_exp(clip_from_local[2]);
 let c3e=cull_vec4_exp(clip_from_local[3]);
 if (c0e>=255 || c1e>=255 || c2e>=255 || c3e>=251 ||
    c0e+ex>=372 || c1e+ey>=372 || c2e+ez>=372) {
  return false;
 }
 // A full span beyond f32 cannot safely be projected by corner offsets.
 if (any(hi*0.5-lo*0.5>float3(asfloat(0x7f7fffffu)*0.5))) {return false;}
 let extent=hi-lo;
 let sx=mul(float4(extent.x,0.,0.,0.), clip_from_local);
 let sy=mul(float4(0.,extent.y,0.,0.), clip_from_local);
 let sz=mul(float4(0.,0.,extent.z,0.), clip_from_local);
 let p0=mul(float4(lo,1.), clip_from_local);
 let p1=p0+sz;
 let p2=p0+sy;
 let p3=p2+sz;
 let p4=p0+sx;
 let p5=p4+sz;
 let p6=p4+sy;
 let p7=p6+sz;
 float4 corners[8]={p0, p1, p2, p3, p4, p5, p6, p7};
 var lo_ndc=float3(3.4e38);
 var hi_ndc=float3(-3.4e38);
 for(var corner=0u;corner<LOD_BOX_CORNERS;corner++) {
  let p=corners[corner];
  if (p.w<1.17549435e-38 || p.z>p.w) {
   return false;
  }
  // Clamp clip coordinates before dividing by p.w so large ratios cannot
  // overflow f32; values beyond ±4*p.w saturate screen UVs identically.
  let bound=p.w*4.;
  let ndc=clamp(p.xyz,float3(-bound),float3(bound))/p.w;
  lo_ndc=min(lo_ndc,ndc);
  hi_ndc=max(hi_ndc,ndc);
 }
 // NDC to the pyramid's texture coordinates, y down.
 let uv_lo=float2(lo_ndc.x,-hi_ndc.y)*0.5+0.5-reach;
 let uv_hi=float2(hi_ndc.x,-lo_ndc.y)*0.5+0.5+reach;
 let size=float2(textureDimensions(cull_pyramid));
 // Clamped as floats, so no conversion leaves u32's range.
 let min_texel=uint2(clamp(uv_lo*size,float2(0.),size-1.));
 let max_texel=uint2(clamp(uv_hi*size,float2(0.),size-1.));
 let texels=max_texel-min_texel;
 // firstLeadingBit(0) is ~0u, which the + 1 wraps to 0.
 var level=max(firstbithigh(max(texels.x,texels.y))+1u,2u)-2u;
 if (any((max_texel>>uint2(level))>(min_texel>>uint2(level))+CULL_OCCLUSION_BLOCK-1u)) {
  level+=1u;
 }
 if (level>=cull_occlusion.levels) {
  return false;
 }
 let first=min_texel>>uint2(level);
 let last=max_texel>>uint2(level);
 var farthest=3.4e38;
 for(var row=0u;row<CULL_OCCLUSION_BLOCK;row++) {
  for(var column=0u;column<CULL_OCCLUSION_BLOCK;column++) {
   let texel=min(first+uint2(column,row),last);
   farthest=min(farthest,cull_pyramid.Load(int3(texel, level)).x);
  }
 }
 return hi_ndc.z<farthest;
}

// A candidate's chosen level: its index in its chain (NO_LEVEL, its own
// mesh), its mesh record word and its bounds in its model's space.
struct CullLevel {
 uint level;
 uint mesh;
 float3 lo;
 float3 hi;
};

// The level `level` of `candidate`: NO_LEVEL is its own mesh, otherwise
// that alternative of its chain.
CullLevel cull_chosen(DrawCandidate candidate,uint level) {
 if (level==NO_LEVEL) {
  return CullLevel(NO_LEVEL,candidate.mesh,candidate.bounds_min,candidate.bounds_max);
 }
 let chosen=cull_chains[candidate.chain].levels[min(level,MAX_MESH_LODS-1u)];
 return CullLevel(level,chosen.mesh,chosen.bounds_min,chosen.bounds_max);
}

// Whether the view chooses `candidate`'s level from its chain.
bool cull_chained(DrawCandidate candidate) {
 return (cull_view.flags&CULL_LOD)!=0u && candidate.chain!=NO_CHAIN;
}

// The level `candidate` draws at pose `model`: the last admissible
// alternative of its chain where the view chooses one, else its own mesh.
CullLevel cull_level(DrawCandidate candidate,float4x4 model) {
 if (cull_chained(candidate)) {
  let levels=min(cull_chains[candidate.chain].count,MAX_MESH_LODS);
  // Coarsest first: the first admissible is the last in the chain.
  for(var step=0u;step<MAX_MESH_LODS;step++) {
   if (step>=levels) {
    break;
   }
   let at=levels-1u-step;
   let level=cull_chains[candidate.chain].levels[at];
   let union_lo=min(candidate.bounds_min,level.bounds_min);
   let union_hi=max(candidate.bounds_max,level.bounds_max);
   let pixels=lod_projected_error(cull_view.lod_clip_from_world,cull_view.lod_magnitude,model,union_lo,union_hi,level.error,cull_view.lod_size);
   if (pixels<=LOD_PIXELS) {
    return CullLevel(at,level.mesh,level.bounds_min,level.bounds_max);
   }
  }
 }
 return cull_chosen(candidate,NO_LEVEL);
}
