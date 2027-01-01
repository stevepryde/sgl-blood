// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include <sgl/packing.slang>
// Adapted from SGL directional filtering. See ../../LICENSE-bevy.txt,
// ../../LICENSE-filament.txt, ../../LICENSE-diligent.txt,
// ../../LICENSE-godot.txt and ../../LICENSE-wicked.txt.
static const uint SGL_MAX_SHADOW_CASCADES=4u;
static const float SGL_SHADOW_CASCADE_OVERLAP=0.2;
static const float SGL_DIRECTIONAL_SHADOW_DEPTH_BIAS=0.02;
static const float SGL_DIRECTIONAL_SHADOW_NORMAL_BIAS=2.5455844;
struct SglShadowCascade {
    float4x4 clip_from_world; // Orthographic reversed-Z [1..0] world -> cascade clip
    float texel_size;         // World-space metres per shadow-map texel
    float far_bound;          // Positive linear view depth (metres) where cascade ends
    float search_padding;     // Metres between storage near plane (z=1) and physical near plane (0 if unpadded)
    float _pad;
};
struct SglCascadeSelection {
    uint primary;             // == cascade_count when beyond all cascades
    uint secondary;
    float blend;              // 0.0 outside overlap band, (0..1) across overlap
};
static const uint SGL_SOFT_SHADOW_TAPS=16u;
static const float2 SGL_VOGEL_OFFSETS[SGL_SOFT_SHADOW_TAPS] = {
 float2(0.1767767,0.0000000),
 float2(-0.2257722,0.2068258),
 float2(0.0345581,-0.3937712),
 float2(0.2845712,0.3711728),
 float2(-0.5222232,-0.0923739),
 float2(0.4946954,-0.3146847),
 float2(-0.1654659,0.6155250),
 float2(-0.3155615,-0.6075944),
 float2(0.6846422,0.2500302),
 float2(-0.7122561,0.2940090),
 float2(0.3433545,-0.7337286),
 float2(0.2537302,0.8089320),
 float2(-0.7647459,-0.4431859),
 float2(0.8971340,-0.1972324),
 float2(-0.5475069,0.7787722),
 float2(-0.1264868,-0.9760897)
};
// Vogel-disc offset `tap`, below SGL_SOFT_SHADOW_TAPS.
float2 sgl_vogel_offset(uint tap) {
 return SGL_VOGEL_OFFSETS[min(tap,SGL_SOFT_SHADOW_TAPS-1u)];
}
float sgl_shadow_pcf_2x2(DepthTexture2DArray shadow_map,SamplerComparisonState comparison,float2 light_local,float depth,int array_index,float4 bounds=float4(0,0,1,1)) {
 let sample_uv=clamp(light_local,bounds.xy,bounds.zw);
 return shadow_map.SampleCmpLevelZero(comparison,float3(sample_uv,array_index),depth);
}

// https://web.archive.org/web/20230210095515/http://the-witness.net/news/2013/09/shadow-mapping-summary-part-1
float sgl_shadow_castano_9tap(DepthTexture2DArray shadow_map,SamplerComparisonState comparison,float2 light_local,float depth,int array_index,float2 shadow_map_size,float2 inv_shadow_map_size,float4 bounds=float4(0,0,1,1)) {
 let uv=light_local*shadow_map_size;
 var base_uv=floor(uv+0.5);
 let s=(uv.x+0.5-base_uv.x);
 let t=(uv.y+0.5-base_uv.y);
 base_uv-=0.5;
 base_uv*=inv_shadow_map_size;

 let uw0=(4.0-3.0*s);
 let uw1=7.0;
 let uw2=(1.0+3.0*s);

 let u0=(3.0-2.0*s)/uw0-2.0;
 let u1=(3.0+s)/uw1;
 let u2=s/uw2+2.0;

 let vw0=(4.0-3.0*t);
 let vw1=7.0;
 let vw2=(1.0+3.0*t);

 let v0=(3.0-2.0*t)/vw0-2.0;
 let v1=(3.0+t)/vw1;
 let v2=t/vw2+2.0;

 var sum=0.0;

 sum+=uw0*vw0*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u0,v0)*inv_shadow_map_size),depth,array_index,bounds);
 sum+=uw1*vw0*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u1,v0)*inv_shadow_map_size),depth,array_index,bounds);
 sum+=uw2*vw0*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u2,v0)*inv_shadow_map_size),depth,array_index,bounds);

 sum+=uw0*vw1*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u0,v1)*inv_shadow_map_size),depth,array_index,bounds);
 sum+=uw1*vw1*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u1,v1)*inv_shadow_map_size),depth,array_index,bounds);
 sum+=uw2*vw1*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u2,v1)*inv_shadow_map_size),depth,array_index,bounds);

 sum+=uw0*vw2*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u0,v2)*inv_shadow_map_size),depth,array_index,bounds);
 sum+=uw1*vw2*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u1,v2)*inv_shadow_map_size),depth,array_index,bounds);
 sum+=uw2*vw2*sgl_shadow_pcf_2x2(shadow_map,comparison,base_uv+(float2(u2,v2)*inv_shadow_map_size),depth,array_index,bounds);

 return sum*(1.0/144.0);
}
float sgl_shadow_remap(float min1,float max1,float min2,float max2,float value) {
 return min2+(value-min1)*(max2-min2)/(max1-min1);
}

// Creates a frame-independent per-pixel rotation matrix using a zero-texture
// 64x64 Hilbert curve + 1D golden-ratio sequence (D-152), avoiding the
// period-15 diagonal phase seams and checkerboard correlation of static IGN
// while keeping stationary shadows completely frame-independent (D-149).
static const uint SGL_SHADOW_HILBERT_BITS=6u;
static const uint SGL_SHADOW_GOLDEN_STEP=0x9E3779B9u;
uint sgl_shadow_hilbert_index(uint2 p) {
 var x=p.x&63u;
 var y=p.y&63u;
 var d=0u;
 for(var i=0u;i<SGL_SHADOW_HILBERT_BITS;i++) {
  let s=32u>>i;
  let rx=uint((x&s)!=0u);
  let ry=uint((y&s)!=0u);
  d+=s*s*((3u*rx)^ry);
  let flip=ry==0u && rx==1u;
  let fx=select(flip, 63u-x, x);
  let fy=select(flip, 63u-y, y);
  x=select(ry==0u, fy, fx);
  y=select(ry==0u, fx, fy);
 }
 return d;
}
float2x2 sgl_shadow_hilbert_rotation(float2 pixel) {
 let h=sgl_shadow_hilbert_index(uint2(max(pixel,float2(0.))))*SGL_SHADOW_GOLDEN_STEP;
 let random_angle=6.283185307179586*(float(h>>8u)*(1.0/16777216.0));
 let m=float2(sin(random_angle),cos(random_angle));
 return float2x2(
  m.y,-m.x,
  m.x,m.y
 );
}
float2 sgl_shadow_fixed_radius(float2 shadow_map_size,float texel_size,float blur_size) {
 // Empirically chosen fudge factor to make PCF look better across different CSM cascades
 let f=sgl_shadow_remap(0.00390625,0.022949219,0.015,0.035,texel_size);
 return f*blur_size/(texel_size*shadow_map_size);
}
static const float SGL_SOFT_SHADOW_WIDE_START_TEXELS=6.0;
static const float SGL_SOFT_SHADOW_WIDE_FULL_TEXELS=12.0;
static const float SGL_RECEIVER_PLANE_STEEPEST=10.;
float3 sgl_receiver_plane_normal(float3 normal,float3 toward_light) {
 let along=dot(normal,toward_light);
 let across=normal-toward_light*along;
 let least=length(across)/SGL_RECEIVER_PLANE_STEEPEST;
 if (abs(along)>=least) {
  return normal;
 }
 return normalize(across+toward_light*(least*select(along>=0., 1., -1.)));
}
static const float SGL_RECEIVER_PLANE_EDGE_ON=1e-20;
float2 sgl_receiver_plane_depth_slope(float3 plane) {
 return -plane.xy/(select(plane.z>=0., 1., -1.)*max(abs(plane.z),SGL_RECEIVER_PLANE_EDGE_ON));
}
// The depth the plane of a receiver at `depth` with `slope` has `offset`
// from it in UV (Filament's z_bias), within the map's range: beyond its far
// plane an empty texel would be nearer the light than the plane.
float sgl_receiver_plane_depth(float depth,float2 slope,float2 offset) {
 return saturate(depth+dot(slope,offset));
}
// One hardware tap `offset` from `light_local`, clamped to `bounds`,
// compared at the depth the receiver's plane has where it lands.
float sgl_sample_shadow_map_plane(DepthTexture2DArray shadow_map,SamplerComparisonState comparison,float2 light_local,float2 offset,float depth,float2 slope,int array_index,float4 bounds) {
 let sample_uv=clamp(light_local+offset,bounds.xy,bounds.zw);
 return shadow_map.SampleCmpLevelZero(comparison,float3(sample_uv,array_index),sgl_receiver_plane_depth(depth,slope,sample_uv-light_local));
}
float sgl_shadow_vogel_pcf(DepthTexture2DArray shadow_map,SamplerComparisonState comparison,float2 light_local,float depth,float2 slope,int array_index,float4 bounds,float2x2 rotation_matrix,float2 uv_offset_scale,float2 shadow_map_size,float max_wide_texels=3.4e38) {
 let scaled=float2x2(rotation_matrix[0]*uv_offset_scale,rotation_matrix[1]*uv_offset_scale);
 let radius_texels=max(uv_offset_scale.x*shadow_map_size.x,uv_offset_scale.y*shadow_map_size.y);
 let wide_metric=min(radius_texels,max_wide_texels);
 var sum=0.0;
 if (wide_metric>SGL_SOFT_SHADOW_WIDE_START_TEXELS) {
  let w_wide=smoothstep(SGL_SOFT_SHADOW_WIDE_START_TEXELS,SGL_SOFT_SHADOW_WIDE_FULL_TEXELS,wide_metric);
  var sum_wide=0.0;
  for(var tap=0u;tap<SGL_SOFT_SHADOW_TAPS;tap++) {
   let sample_offset=mul(sgl_vogel_offset(tap),scaled);
   sum+=sgl_sample_shadow_map_plane(shadow_map,comparison,light_local,sample_offset,depth,slope,array_index,bounds);
   sum_wide+=sgl_sample_shadow_map_plane(shadow_map,comparison,light_local,-sample_offset,depth,slope,array_index,bounds);
  }
  return (sum+w_wide*sum_wide)/(float(SGL_SOFT_SHADOW_TAPS)*(1.0+w_wide));
 }
 for(var tap=0u;tap<SGL_SOFT_SHADOW_TAPS;tap++) {
  let sample_offset=mul(sgl_vogel_offset(tap),scaled);
  sum+=sgl_sample_shadow_map_plane(shadow_map,comparison,light_local,sample_offset,depth,slope,array_index,bounds);
 }
 return sum/float(SGL_SOFT_SHADOW_TAPS);
}
float2 sgl_shadow_blocker_texel_sized(DepthTexture2DArray shadow_map,float2 uv,float depth,int array_index,float2 size_f,int2 max_texel) {
 let texel=clamp(int2(floor(uv*size_f)),int2(0),max_texel);
 let blocker=shadow_map[uint3(texel,array_index)];
 return select(blocker>depth, float2(blocker,1.), float2(0.));
}

// The blocker test at the tap `offset` from `light_local` on a 2D map,
// clamped to `bounds`, for the receiver's plane where it lands, and no
// farther from the light than the receiver at `depth` (D-124): what lies
// beyond the receiver cannot hide any of the light from it.
float2 sgl_shadow_plane_blocker_sized(DepthTexture2DArray shadow_map,float2 light_local,float2 offset,float depth,float2 slope,int array_index,float4 bounds,float2 size_f,int2 max_texel) {
 let uv=clamp(light_local+offset,bounds.xy,bounds.zw);
 return sgl_shadow_blocker_texel_sized(shadow_map,uv,max(depth,sgl_receiver_plane_depth(depth,slope,uv-light_local)),array_index,size_f,max_texel);
}

// The soft filter's blocker search on one 2D map: the 16-tap Vogel disc
// turned by `rotation` (static spatial IGN as the filter turns it), its unit
// offsets `search` long in UV. The mean depth of the texels that block the
// plane of a receiver at `depth` with `slope`, and how many do. Loop bound
// SGL_SOFT_SHADOW_TAPS is a compile-time constant (AR-12).
float2 sgl_shadow_blocker_search_16(DepthTexture2DArray shadow_map,float2 light_local,float depth,float2 slope,int array_index,float4 bounds,float2x2 rotation,float2 search,float2 size_f,int2 max_texel,float physical_near) {
 let scaled=float2x2(rotation[0]*search,rotation[1]*search);
 var sum=float2(0.);
 for(var tap=0u;tap<SGL_SOFT_SHADOW_TAPS;tap++) {
  // Casters beyond the physical near plane are pancaked. Clamp each
  // contribution before averaging so mixed depths keep the same penumbra.
  let blocker=sgl_shadow_plane_blocker_sized(shadow_map,light_local,mul(sgl_vogel_offset(tap),scaled),depth,slope,array_index,bounds,size_f,max_texel);
  sum+=float2(min(blocker.x,physical_near),blocker.y);
 }
 return float2(sum.x/max(sum.y,1.),sum.y);
}
float3 sgl_shadow_receiver_offset(float3 position,float3 surface_normal,float3 toward_light,float texel_size,float normal_bias,float depth_bias) {
 let normal_offset=normal_bias*texel_size*surface_normal;
 let depth_offset=depth_bias*toward_light;
 return position+normal_offset+depth_offset;
}

// Directional-shadow receiver offset (Filament ef1a133's normal-offset scaling
// in shaders/src/surface_shadowing.glsl 52-55, Apache-2.0,
// ../../LICENSE-filament.txt): scales the normal offset along `surface_normal`
// by sin(theta) = length(N - L * dot(N, L)), plus `depth_bias` toward
// `toward_light`. Shifting along `surface_normal` gives zero normal offset
// head-on (sin 0 = 0, preventing thin-junction leaks under two-sided casters)
// while keeping exact slope clearance h = normal_bias * texel_size * tan(theta)
// + depth_bias across all cascades and PCF filters.
float3 sgl_shadow_receiver_offset_directional(float3 position,float3 surface_normal,float3 toward_light,float texel_size,float normal_bias=SGL_DIRECTIONAL_SHADOW_NORMAL_BIAS,float depth_bias=SGL_DIRECTIONAL_SHADOW_DEPTH_BIAS) {
 let sin_theta=length(surface_normal-toward_light*dot(surface_normal,toward_light));
 let normal_offset=(normal_bias*texel_size*sin_theta)*surface_normal;
 let depth_offset=depth_bias*toward_light;
 return position+normal_offset+depth_offset;
}

SglCascadeSelection sgl_select_cascade(float linear_view_depth,uint cascade_count,SglShadowCascade cascades[SGL_MAX_SHADOW_CASCADES],
                                        float overlap_fraction=SGL_SHADOW_CASCADE_OVERLAP) {
    let n=min(cascade_count,SGL_MAX_SHADOW_CASCADES);
    for(uint i=0;i<SGL_MAX_SHADOW_CASCADES;i++) {
        if (i>=n) break;
        let far_bound=cascades[i].far_bound;
        if (linear_view_depth<far_bound) {
            let next_near=far_bound-overlap_fraction*abs(far_bound);
            let blend=i+1<n ? saturate((linear_view_depth-next_near)/max(far_bound-next_near,1e-6)) : 0.0;
            return SglCascadeSelection(i,min(i+1,n-1),blend);
        }
    }
    return SglCascadeSelection(n,n,0.0);
}
float4 sgl_shadow_cascade_uvz(float4x4 clip_from_world,float3 offset_world_pos) {
    let clip=sgl_mul_mat4(clip_from_world,float4(offset_world_pos,1.0));
    if (clip.w<=0) return float4(0);
    let ndc=clip.xyz/clip.w;
    if (any(abs(ndc.xy)>1.0) || ndc.z<0 || ndc.z>1) return float4(0);
    return float4(sgl_ndc_to_uv(ndc.xy),ndc.z,1.0);
}
float2 sgl_directional_cascade_plane_slope(float4x4 m,float texel_size,float2 map_size,float3 n) {
    let row2=sgl_mat4_row(m,2).xyz;
    let metres=texel_size*map_size;
    let scale=0.5*metres*metres*dot(row2,row2);
    return sgl_receiver_plane_depth_slope(float3(dot(sgl_mat4_row(m,0).xyz,n)*scale.x,
        -dot(sgl_mat4_row(m,1).xyz,n)*scale.y,dot(row2,n)));
}
float sgl_shadow_pcss_cascade(DepthTexture2DArray shadow_map,SamplerComparisonState cmp_sampler,SglShadowCascade cascade,
    uint layer,float3 world_pos,float3 surface_normal,float3 toward_light,float light_disc_radius,float shadow_softness,float2 frag_coord_xy) {
    let offset=sgl_shadow_receiver_offset_directional(world_pos,surface_normal,toward_light,cascade.texel_size);
    let p=sgl_shadow_cascade_uvz(cascade.clip_from_world,offset);
    if (p.w<=0) return 1.0;
    if (shadow_softness<=0) return sgl_shadow_pcf_2x2(shadow_map,cmp_sampler,p.xy,p.z,int(layer));
    let size=float2(textureDimensions(shadow_map));
    let z_range=1.0/length(sgl_mat4_row(cascade.clip_from_world,2).xyz);
    let physical_near=1.0-cascade.search_padding/z_range;
    let factor=light_disc_radius*z_range/(cascade.texel_size*size);
    let search=factor*max(0.0,physical_near-p.z);
    let fixed=sgl_shadow_fixed_radius(size,cascade.texel_size,shadow_softness);
    let slope=sgl_directional_cascade_plane_slope(cascade.clip_from_world,cascade.texel_size,size,sgl_receiver_plane_normal(surface_normal,toward_light));
    let rotation=sgl_shadow_hilbert_rotation(frag_coord_xy);
    let bounds=float4(0,0,1,1);
    if (any(search>fixed)) {
        let blockers=sgl_shadow_blocker_search_16(shadow_map,p.xy,p.z,slope,int(layer),bounds,rotation,search,size,int2(size)-1,physical_near);
        let penumbra=factor*max(0.0,blockers.x-p.z);
        if (any(penumbra>fixed)) return sgl_shadow_vogel_pcf(shadow_map,cmp_sampler,p.xy,p.z,slope,int(layer),bounds,rotation,max(fixed,penumbra),size);
    }
    return sgl_shadow_castano_9tap(shadow_map,cmp_sampler,p.xy,p.z,int(layer),size,1.0/size);
}
float sgl_sample_csm(DepthTexture2DArray shadow_map,SamplerComparisonState cmp_sampler,
    SglShadowCascade cascades[SGL_MAX_SHADOW_CASCADES],uint count,float linear_view_depth,float3 world_pos,
    float3 normal,float3 toward_light,float disc_radius,float softness,float2 pixel) {
    let c=sgl_select_cascade(linear_view_depth,count,cascades);
    if (c.primary>=min(count,SGL_MAX_SHADOW_CASCADES)) return 1.0;
    let a=sgl_shadow_pcss_cascade(shadow_map,cmp_sampler,cascades[c.primary],c.primary,world_pos,normal,toward_light,disc_radius,softness,pixel);
    if (c.blend<=0) return a;
    let b=sgl_shadow_pcss_cascade(shadow_map,cmp_sampler,cascades[c.secondary],c.secondary,world_pos,normal,toward_light,disc_radius,softness,pixel);
    return lerp(a,b,c.blend);
}
