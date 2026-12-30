// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Shared by the world-space reflection classification, trace and denoiser:
// the receiver G-buffer, the reduced tracing grid and camera
// reconstruction, as Wicked Engine's RT reflection passes read them
// (world_reflections.wgsl header), and the one owner of the tracing grid's
// pixel selection and the ray list's packing.
struct WorldParams {
 // The camera as it rasterized, with the frame's jitter: the depth
 // buffer's.
 float4x4 inverse_view_projection;
 // This frame's clip position to the previous frame's, neither with its
 // frame's jitter (TemporalView::reprojection).
 float4x4 reprojection;
 // xyz eye; w the reversed-Z infinite projection's near plane.
 float4 eye;
 // Full and reduced (tracing) resolutions: width, height, 1/width, 1/height.
 float4 full;
 float4 reduced;
 // Frames since the last reset; 0 resets history.
 uint frame;
 // The rays the classification listed this frame, copied in after it
 // (world.rs), so the trace's compute stage reads no storage buffer
 // (the architecture's Bind groups).
 uint rays;
 // Alpha roughness below which the screen-space method traces a lobe.
 float traced;
 // Hybrid query limit and virtual distance of escaped sky, in metres.
 float range;
 // The previous frame's near plane, which wrote the depth history.
 float previous_near;
 // Width of the screen-space method's fade below its cutoff, in
 // perceptual roughness.
 float fade;
 // Previous-minus-current raster jitter in +y-down UV space, aligning the
 // depth disocclusion lookup with the previous frame's jittered depth grid.
 float2 jitter_delta;
 // Only the ray lobe varies over time. Retain both unused sequence
 // fields for the 240-byte uniform layout.
 uint2 jitter;
 uint2 ray_sequence;
 uint2 resolve_sequence;
 // The half of the history pair this frame writes.
 uint halfValue;
 // Tracing the opaque lobe directly in hardware, without screen-space rays.
 uint direct;
};
[[vk::binding(0, 3)]] DepthTexture2D world_depth;
[[vk::binding(1, 3)]] Texture2D<float4> world_normal;
[[vk::binding(2, 3)]] Texture2D<float4> world_material;
[[vk::binding(3, 3)]] Texture2D<float4> world_f0;
[[vk::binding(4, 3)]] ConstantBuffer<WorldParams> world;
// The surface depth (the Surface contract, specs/sgl3d-architecture.md),
// which the classification, the temporal pass and the upsample read.
[[vk::binding(7, 3)]] DepthTexture2D world_surface_depth;

// Full-resolution pixels per tracing pixel on each axis (world.rs
// DOWNSCALE).
static const uint WORLD_DOWNSCALE=2u;
// The classification's workgroups: tiles of WORLD_TILE squared tracing
// pixels (world.rs classify::TILE).
static const uint WORLD_TILE=8u;
// The trace's threads in a workgroup, and its workgroups in a row of its
// indirect dispatch, small so that ordinary frames span several rows
// (world.rs WORLD_TRACE_THREADS, WORLD_GROUP_ROW).
static const uint WORLD_TRACE_THREADS=64u;
static const uint WORLD_GROUP_ROW=64u;
static const float WORLD_PI=3.14159265359;

// The largest finite binary16 value, which the stage's Rgba16Float targets
// hold: a larger one stores +infinity.
static const float WORLD_HALF_MAX=65504.;
// Wicked surfaceHF.hlsli min_roughness.
static const float WORLD_MIN_ROUGHNESS=0.045;
static const float WORLD_MIRROR_ROUGHNESS=.05;

// The lobe SSR traces (the coat of a coated receiver, else the base): its
// normal, perceptual roughness, and whether the screen-space method traces it.
struct WorldReceiver {
 float depth;
 float3 normal;
 float roughness;
 bool traced;
};
WorldReceiver world_receiver(int2 p) {
 let q=world_clamped(p);
 let depth=world_depth[q];
 let normals=world_normal[q];
 let material=gbuffer_material(world_material[q]);
 let lit=gbuffer_lit(world_f0[q]);
 let roughness=gbuffer_traced_roughness(material,lit);
 return WorldReceiver(depth,gbuffer_reflection_normal(normals,material.coat),roughness,world_traces(depth,lit,roughness));
}
// A receiver pixel the classification already listed to trace (`lit == true`):
// needs no `world_f0` load, leaving the trace's 16th sampled-texture slot free
// for `world_anisotropy` (`gbuffer_environment_scale`, S3D-1).

// What the denoiser compares of two traced lobes: device depth, normal and
// perceptual roughness.
struct WorldSurface {
 float depth;
 float3 normal;
 float roughness;
};
WorldSurface world_surface(WorldReceiver receiver) {
 return WorldSurface(receiver.depth,receiver.normal,receiver.roughness);
}
// How far reduced texel `texel`'s selected surface is the surface
// `surface` that reads it: 1 where depth, normal and roughness
// agree, falling towards 0 across a silhouette or a crease. Godot Engine's
// half-resolution SSR resolve weight (get_sample in
// servers/rendering/renderer_rd/shaders/effects/
// screen_space_reflection_resolve.glsl 23-55, revision
// ed1daf0bf001b61586d9930840f2f1394092c079, 4.7.2-stable, unchanged at
// master 203bf0a23fd7d90a860917e66de08e20d2596244, MIT, see
// LICENSE-godot.txt), with its factors: its depths are device depths, as
// Godot's are (the depth buffer and its half-resolution copy), and its
// roughness perceptual, as Godot's normal-roughness buffer holds it.
// Modified: translated to WGSL; it takes decoded surfaces; each term is its
// exponent, which world_same_depth and world_surface_edge share (#815).
static const float WORLD_SURFACE_DEPTH_FACTOR=2048.;
static const float WORLD_SURFACE_NORMAL_FACTOR=32.;
static const float WORLD_SURFACE_ROUGHNESS_FACTOR=16.;
float world_depth_exponent(float difference) {
 return abs(difference)*WORLD_SURFACE_DEPTH_FACTOR;
}
float world_normal_exponent(float3 a,float3 b) {
 return clamp(1.-dot(a,b),0.,1.)*WORLD_SURFACE_NORMAL_FACTOR;
}
float world_roughness_exponent(float a,float b) {
 return abs(a-b)*WORLD_SURFACE_ROUGHNESS_FACTOR;
}
float world_same_surface(WorldSurface texel,WorldSurface surface) {
 let weight_depth=world_same_depth(texel.depth,surface.depth);
 let weight_normal=exp(-world_normal_exponent(surface.normal,texel.normal));
 let weight_roughness=exp(-world_roughness_exponent(surface.roughness,texel.roughness));
 return weight_depth*weight_normal*weight_roughness;
}
// world_same_surface's depth term alone, which the resolve's spatial reuse
// weighs a neighbour's rays by: how far a texel whose surface lies at
// device depth `texel` is the surface at `depth`.
float world_same_depth(float texel,float depth) {
 return exp(-world_depth_exponent(depth-texel));
}
// Whether texel surface `texel` meets its neighbour `neighbor` at an edge,
// where the texel departs from the line through its two neighbours on that
// neighbour's axis by half of `departure` in device depth:
// world_same_surface below one half, with its depth term taken on that
// departure rather than on the step between the two. Device depth is
// affine in screen space over a plane, so with full pixel coordinates
// a plane's departure is 0 at any slope and only a silhouette or a crease
// breaks it. SVGF compensates its depth edge-stopping for slope the same
// way, dividing the step by the depth gradient (Schied et al. 2017,
// "Spatiotemporal Variance-Guided Filtering"; NVIDIA Falcor
// 759aad033ff610fb0d82c74f7e0a508d0096d5f2,
// Source/RenderPasses/SVGFPass/SVGFAtrous.ps.slang 97 and 122-124,
// SVGFCommon.slang 35-54); this takes the idea, not that code. The same
// depth term on another argument; the normal and roughness terms are
// Godot's between the two. Below one half: where the exponents' sum
// exceeds ln 2.
static const float WORLD_LN_2=.69314718;
bool world_surface_edge(float departure,WorldSurface texel,WorldSurface neighbor) {
 return world_depth_exponent(departure)+world_normal_exponent(texel.normal,neighbor.normal)+world_roughness_exponent(texel.roughness,neighbor.roughness)>WORLD_LN_2;
}
// Whether a blended receiver is the surface at `p`, whose opaque depth is
// `depth`: its opaque surface, which composes its fallback alone there,
// traces no world ray, and the G-buffer's motion there is the receiver's.
bool world_under_receiver(int2 p,float depth) {
 return gbuffer_under_receiver(world_surface_depth[world_clamped(p)],depth);
}
int2 world_clamped(int2 p) {
 return clamp(p,int2(0),int2(world.full.xy)-int2(1));
}
// Whether a receiver of `depth`, `lit` and traced `roughness` has a lobe
// the screen-space method traces, which world-space rays fill.
bool world_traces(float depth,bool lit,float roughness) {
 return depth>0. && lit && specular_traces(roughness,world.traced);
}
// Low-discrepancy spatio-temporal sampler: a 64x64 Hilbert-curve spatial R2
// shift (Roberts 2018 plastic constant in 32-bit fixed point) combined
// modulo 2^32 with a permuted 2D Sobol (0, 2)-sequence in time, whose point
// for the frame is the same at every pixel, so the CPU computes it
// (world.rs FrameSequence). Zero textures, zero bindings, AR-12 bounded
// loops.
static const uint WORLD_HILBERT_BITS=6u;
static const uint2 WORLD_R2_STEP=uint2(0xC13FA9A9u,0x91E10DA6u);
uint world_hilbert_index(uint2 p) {
 var x=p.x&63u;
 var y=p.y&63u;
 var d=0u;
 for (var i=0u;i<WORLD_HILBERT_BITS;i++) {
  let s=32u>>i;
  let rx=uint((x&s)!=0u);
  let ry=uint((y&s)!=0u);
  d+=s*s*((3u*rx)^ry);
  if (ry==0u) {
   if (rx==1u) {
    x=63u-x;
    y=63u-y;
   }
   let tmp=x;
   x=y;
   y=tmp;
  }
 }
 return d;
}
// Pixel `p`'s bits of the ray sequence point.
uint2 world_random_bits(uint2 p,uint2 sequence) {
 return world_hilbert_index(p)*WORLD_R2_STEP+sequence;
}

// A block's four candidates, starting at a fixed offset. Clamp for a
// one-pixel side, whose reduced grid still has one texel.
static const uint WORLD_BLOCK_PIXELS=WORLD_DOWNSCALE*WORLD_DOWNSCALE;
uint world_block_index(uint2 offset) {
 return offset.y*WORLD_DOWNSCALE+offset.x;
}
uint2 world_block_offset(uint index) {
 return uint2(index%WORLD_DOWNSCALE,index/WORLD_DOWNSCALE);
}
// Crystal's 4x4 Latin square gives every row and column each offset
// once without changing which normal a stationary block samples.
uint world_preferred_pixel(uint2 tracing) {
 let packed=1320229860u;
 let idx=((tracing.x&3u)<<3u)+((tracing.y&3u)<<1u);
 return (packed>>idx)&3u;
}
int2 world_traced_pixel(uint2 tracing,uint attempt) {
 let preferred=world_preferred_pixel(tracing);
 let offset=world_block_offset((preferred+attempt)%WORLD_BLOCK_PIXELS);
 return world_clamped(int2(tracing*WORLD_DOWNSCALE+offset));
}
// The denoiser's tiles: squares of WORLD_TILE tracing pixels, the
// classification's workgroups and the resolve's and temporal pass's, 2 by 2
// of the upsample's, over the full-resolution frame, whose last column or
// row on an odd side holds no tracing pixel but lies in a tile.
uint2 world_tile_grid() {
 let side=WORLD_TILE*WORLD_DOWNSCALE;
 return (uint2(world.full.xy)+uint2(side-1u))/side;
}
// The compact list indexes entries by dispatch order. The ray count and
// receiver offsets are indexed by frame tile so neighbours can look them
// up directly. Each of the 64 blocks needs two bits (x, then y).
static const uint WORLD_BLOCKS_PER_WORD=16u;
static const uint WORLD_OFFSET_WORDS=WORLD_TILE*WORLD_TILE/WORLD_BLOCKS_PER_WORD;
struct WorldTile {
 uint entry;
 uint rays;
 uint offsets[WORLD_OFFSET_WORDS];
};
uint world_tile_index(uint2 tile) {
 return tile.y*world_tile_grid().x+tile.x;
}
uint world_offset_shift(uint lane) {
 return 2u*(lane%WORLD_BLOCKS_PER_WORD);
}
// A denoiser tile list's entry (world_reflections_classify.wgsl,
// world_prepare_tiles): the tile's coordinates in 15 bits each and
// WORLD_TILE_RETIRES where the tile's outputs are cleared rather than
// denoised; WORLD_TILE_NONE past the list's end.
static const uint WORLD_TILE_RETIRES=0x80000000u;
static const uint WORLD_TILE_NONE=0xffffffffu;
uint world_pack_tile(uint2 tile,bool retires) {
 return tile.x|(tile.y<<15u)|select(retires, WORLD_TILE_RETIRES, 0u);
}
uint2 world_unpack_tile(uint entry) {
 return uint2(entry&0x7fffu,(entry>>15u)&0x7fffu);
}
// A listed ray: its full-resolution pixel's coordinates in 16 bits each, as
// FidelityFX SSSR packs its denoiser tiles' (ffx_sssr_callbacks_hlsl.h
// 418–421, StoreDenoiserTile), where its ray list's PackRayCoords gives x 15
// bits and y 14 beside copy flags SGL3D has no use for.
uint world_pack_ray(uint2 pixel) {
 return pixel.x|(pixel.y<<16u);
}

// Ray `index`'s texel of the ray list, which holds a ray a tracing pixel
// at most.
uint2 world_ray_texel(uint index) {
 let width=uint(world.reduced.x);
 return uint2(index%width,index/width);
}
// Wicked globals.hlsli reconstruct_position; linear depth for SGL3D's infinite
// reversed-Z projection.
float3 world_position(float2 uv,float z) {
 let h=mul(float4(uv.x*2.-1.,(1.-uv.y)*2.-1.,z,1.),world.inverse_view_projection);
 return h.xyz/h.w;
}
float world_linear_depth(float z) {
 return linear_depth(world.eye.w,z);
}

static const float WORLD_FLT_MAX=3.402823466e+38;
// A receiver pixel the classification already listed to trace (`lit == true`):
// needs no `world_f0` load, leaving the trace's 16th sampled-texture slot free
// for `world_anisotropy` (`gbuffer_environment_scale`, S3D-1).
WorldSurface world_traced_receiver(int2 p) {
 let q=world_clamped(p);
 let depth=world_depth[q];
 let normals=world_normal[q];
 let material=gbuffer_material(world_material[q]);
 return WorldSurface(depth,gbuffer_reflection_normal(normals,material.coat),gbuffer_traced_roughness(material,true));
}
float2 world_random(uint2 p,uint2 sequence) {
 return float2(world_random_bits(p,sequence)>>uint2(8u))*(1./16777216.);
}
uint2 world_unpack_ray(uint word) {
 return uint2(word&0xffffu,word>>16u);
}
